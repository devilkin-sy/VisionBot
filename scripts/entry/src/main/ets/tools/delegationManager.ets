import hilog from '@ohos.hilog';
// import { OpenAICompatProvider } from './OpenAICompatProvider'
import { AgentProvider } from './agentProvider'
import { OpenAIMessage, ContentPart, LLMResponse } from '../openaiFeature/ProtocolTypes'
import {
  DELEGATION_FOREGROUND_TEXT,
  HANDOFF_MAX_CHARS,
  DELEGATION_MAX_TOKENS,
  DELEGATION_TEMPERATURE
} from './visionbotConstants'

const TAG: string = 'delegationManager';
const DOMAIN: number = 0xFF00;

// ========== 数据结构 ==========

/** delegation 解析结果 */
class DelegationRequest {
  foregroundText: string = DELEGATION_FOREGROUND_TEXT
  question: string = ''
  originalForegroundText: string = ''
  rawText: string = ''
  rawQuestion: string = ''
}

/** 异步 delegation 任务 */
class DelegationJob {
  taskId: string = ''
  question: string = ''
  promise: Promise<string> | null = null
  done: boolean = false
  result: string = ''
  error: string = ''
}

/** 已完成的 delegation 结果（FIFO 队列消费） */
export class DelegationHandoff {
  taskId: string = ''
  question: string = ''
  summary: string = ''
}

// ========== 字符串工具 ==========

function truncateText(text: string, maxChars: number): string {
  let value = text.trim()
  if (value.length <= maxChars) {
    return value
  }
  return value.substring(0, Math.max(0, maxChars - 20)).trimEnd() + '\n...[已截断]'
}

function compactWhitespace(text: string): string {
  let value = text.replace(/\s+/g, ' ').trim()
  return value
}

/**
 * 对齐 JoyAI build_background_handoff_summary。
 * 构建有界摘要供主程序展示。
 */
function buildHandoffSummary(question: string, result: string): string {
  let answer = result.trim()
  if (!answer) {
    return ''
  }

  let parts: string[] = []
  parts.push(`用户委托问题: ${question.trim()}`)

  // 对齐 _strip_structured_blocks_for_handoff：去除 JSON/HTML 代码块
  let explanation = stripStructuredBlocks(answer)
  if (!explanation) {
    explanation = answer
  }
  if (explanation) {
    parts.push('核心内容摘录:\n' + truncateText(explanation, Math.floor(HANDOFF_MAX_CHARS / 2)))
  }

  return truncateText(parts.filter(p => p).join('\n\n'), HANDOFF_MAX_CHARS)
}

/**
 * 对齐 _strip_structured_blocks_for_handoff。
 * 去除 HTML/JSON 代码块。
 */
function stripStructuredBlocks(text: string): string {
  let value = text
  // 去除 ```html ... ``` 或 ```json ... ```
  value = value.replace(/```[ \t]*(?:html|json)[ \t]*\r?\n[\s\S]*?(?:\r?\n```|$)/gi, '')
  // 去除 <!doctype html> 或 <html> 之后的内容
  let doctypeMatch = value.match(/<!doctype\s+html\b/i)
  let htmlMatch = value.match(/<html\b/i)
  let startMatches: number[] = []
  if (doctypeMatch) {
    startMatches.push(doctypeMatch.index!)
  }
  if (htmlMatch) {
    startMatches.push(htmlMatch.index!)
  }
  if (startMatches.length > 0) {
    let minStart = Math.min(...startMatches)
    value = value.substring(0, minStart)
  }
  return value.trim()
}

// ========== DelegationManager ==========

export class DelegationManager {
  // ----- delegation provider（独立于 SystemChunk 的 summary provider） -----
  private provider: AgentProvider
  private model: string

  // ----- 异步 delegation 任务追踪（多并发） -----
  private pendingJobs: DelegationJob[] = []

  // ----- 已完成的结果队列（FIFO 消费） -----
  private completedHandoffs: DelegationHandoff[] = []

  constructor(
    provider: AgentProvider,
    model: string = ''
  ) {
    this.provider = provider
    this.model = model
  }

  // ================================================================
  //  写接口（主程序 -> DelegationManager）
  // ================================================================

  /**
   * VL 模型返回后调用。解析 rawText 中是否含 </delegation>。
   * 如有 delegation：
   *   - fire-and-forget 启动异步 background task
   *   - 返回 taskId（供主程序追踪）
   * 如无 delegation：
   *   - 返回 ''
   *
   * 对齐 JoyAI handle_foreground_response。
   */
  handleResponse(rawText: string): string {
    const delegation = this.parseDelegation(rawText)
    if (delegation === null) {
      return ''
    }

    // 启动异步 delegation task（fire-and-forget）
    return this.submitDelegationTask(delegation)
  }

  // ================================================================
  //  读接口（DelegationManager -> 主程序）
  // ================================================================

  /**
   * 非阻塞提取已完成的 delegation 结果。
   * 返回 FIFO 队列中的所有已完成结果，主程序负责展示。
   *
   * 对齐 JoyAI _resolve_prompt_for_inference 中的 handoff 消费逻辑，
   * 但结果不注入 prompt，而是返回给主程序。
   */
  prepareForInference(): DelegationHandoff[] {
    const results: DelegationHandoff[] = []

    // 遍历 pendingJobs，提取已完成的（非阻塞）
    const remainingJobs: DelegationJob[] = []
    for (let i = 0; i < this.pendingJobs.length; i++) {
      const job = this.pendingJobs[i]
      if (job.done) {
        // 已完成 -> 提取结果到 completedHandoffs
        if (job.result) {
          const handoff = new DelegationHandoff()
          handoff.taskId = job.taskId
          handoff.question = job.question
          handoff.summary = job.result
          this.completedHandoffs.push(handoff)
          hilog.info(DOMAIN, TAG,
            `delegation task ${job.taskId} completed, summary chars=${job.result.length}`)
        } else if (job.error) {
          hilog.warn(DOMAIN, TAG,
            `delegation task ${job.taskId} failed: ${job.error}`)
        }
      } else {
        // 未完成 -> 保留在 pendingJobs
        remainingJobs.push(job)
      }
    }
    this.pendingJobs = remainingJobs

    // 返回所有已完成的结果（FIFO）
    while (this.completedHandoffs.length > 0) {
      results.push(this.completedHandoffs.shift()!)
    }

    return results
  }

  /**
   * 是否有正在进行的 delegation 任务。
   */
  hasPendingTasks(): boolean {
    return this.pendingJobs.length > 0
  }

  /**
   * 是否有未消费的已完成结果。
   */
  hasCompletedHandoffs(): boolean {
    return this.completedHandoffs.length > 0
  }

  // ================================================================
  //  内部：delegation 解析
  // ================================================================

  /**
   * 对齐 JoyAI parse_delegation。
   * 从模型输出中提取 </delegation> 标签后的 question。
   *
   * 支持两种格式：
   *   1. </response> 前台文本 </delegation> 问题
   *   2. </response> 前台文本 <delegation> 问题（容错）
   */
  private parseDelegation(text: string): DelegationRequest | null {
    if (!text) {
      return null
    }

    const rawText = text
    const lowerText = text.toLowerCase()

    // 查找 </delegation> 和 <delegation> 标签
    let closeIdx = lowerText.indexOf('</delegation>')
    let openIdx = lowerText.indexOf('<delegation>')

    let tagIndex = -1
    let tagSize = 0

    if (closeIdx >= 0 && openIdx >= 0) {
      if (closeIdx < openIdx) {
        tagIndex = closeIdx
        tagSize = '</delegation>'.length
      } else {
        tagIndex = openIdx
        tagSize = '<delegation>'.length
      }
    } else if (closeIdx >= 0) {
      tagIndex = closeIdx
      tagSize = '</delegation>'.length
    } else if (openIdx >= 0) {
      tagIndex = openIdx
      tagSize = '<delegation>'.length
    } else {
      return null
    }

    const originalForegroundText = rawText.substring(0, tagIndex).trim()
    const rawQuestion = rawText.substring(tagIndex + tagSize).trim()
    const question = cleanDelegationQuestion(rawQuestion)

    if (!question) {
      return null
    }

    const req = new DelegationRequest()
    req.foregroundText = DELEGATION_FOREGROUND_TEXT
    req.question = question
    req.originalForegroundText = originalForegroundText
    req.rawText = rawText
    req.rawQuestion = rawQuestion
    return req
  }

  // ================================================================
  //  内部：异步 delegation 任务
  // ================================================================

  /**
   * 提交异步 delegation task（fire-and-forget）。
   * 对齐 JoyAI handle_foreground_response 中的 asyncio.create_task。
   * 返回 taskId。
   */
  private submitDelegationTask(delegation: DelegationRequest): string {
    const taskId = `delegation-${Date.now()}`
    const question = delegation.question

    const job = new DelegationJob()
    job.taskId = taskId
    job.question = question
    job.done = false
    job.result = ''
    job.error = ''

    // 创建 promise（fire-and-forget）
    job.promise = this.runDelegationTask(taskId, question)

    // promise 完成时设置 done 标志
    if (job.promise !== null) {
      job.promise.then((summary: string) => {
        job.done = true
        job.result = summary
      }).catch((e: Error) => {
        hilog.error(DOMAIN, TAG, `delegation task ${taskId} failed: ${e}`)
        job.done = true
        job.error = e.message
      })
    }

    this.pendingJobs.push(job)

    hilog.info(DOMAIN, TAG,
      `submitted delegation task ${taskId}, question="${truncateText(question, 100)}"`)

    return taskId
  }

  /**
   * 执行 delegation 任务。
   * 对齐 JoyAI _solve_via_openai：纯文本 question 调用 OpenAI 兼容 API。
   * 不携带图像帧。
   */
  private async runDelegationTask(taskId: string, question: string): Promise<string> {
    const startTime = Date.now()

    try {
      // 构造 messages：user question 直接发送
      const userMsg = new OpenAIMessage()
      userMsg.role = 'user'

      const textPart = new ContentPart()
      textPart.type = 'text'
      textPart.text = question
      userMsg.content = [textPart]

      const options: Record<string, string | number> = {
        'max_tokens': DELEGATION_MAX_TOKENS,
        'temperature': DELEGATION_TEMPERATURE
      }

      hilog.info(DOMAIN, TAG,
        `delegation task ${taskId} calling background API, model=${this.model}`)

      const response: LLMResponse = await this.provider.chatRaw(
        [userMsg],
        this.model,
        options
      )

      const latencyMs = Date.now() - startTime
      const resultText = response.content || ''
      hilog.info(DOMAIN, TAG, `获得delegation结果: ${resultText}`)

      if (!resultText) {
        hilog.warn(DOMAIN, TAG,
          `delegation task ${taskId} returned empty, finishReason=${response.finishReason}`)
        return ''
      }

      // 构建有界摘要
      const summary = buildHandoffSummary(question, resultText)

      hilog.info(DOMAIN, TAG,
        `delegation task ${taskId} done, latency=${latencyMs}ms, ` +
        `resultChars=${resultText.length}, summaryChars=${summary.length}`)

      return summary
    } catch (e) {
      const latencyMs = Date.now() - startTime
      hilog.error(DOMAIN, TAG,
        `delegation task ${taskId} failed after ${latencyMs}ms: ${e}`)
      throw new Error(`delegation task ${taskId} failed: ${e}`)
    }
  }
}

// ========== 模块级工具函数 ==========

/**
 * 对齐 JoyAI clean_delegation_question_for_display。
 * 去除内部路由标记，保留实际用户问题。
 */
function cleanDelegationQuestion(question: string): string {
  let value = question.trim()
  if (!value) {
    return ''
  }
  // 去除 "请回答这道简答题：" 等前缀
  value = value.replace(
    /^\s*请(?:回答|解答)这道(?:简答题|数学题|题目|问题)[，,、\s]*(?:并(?:提供|给出)必要的推理过程和最终答案)?[：:]\s*/,
    ''
  )
  // 压缩多余空格
  value = value.replace(/[ \t]{2,}/g, ' ')
  value = value.replace(/([:：])\s+/g, '$1')
  value = value.replace(/\s+\n/g, '\n')
  value = value.replace(/\n{3,}/g, '\n\n')
  return value.trim()
}
