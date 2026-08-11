import common from '@ohos.app.ability.common'
import hilog from '@ohos.hilog'
import util from '@ohos.util'
import { LLMResponse, OpenAIMessage, ContentPart } from '../openaiFeature/ProtocolTypes'
import { LlamaEngine, TokenStream, TokenChunk } from '../engine/LlamaEngine'
import { findModelById } from '../engine/ModelInfo'
import { DEFAULT_SYSTEM_PROMPT, MAIN_MAX_TOKENS } from './visionbotConstants'

const TAG: string = 'LocalVlmProvider'
const DOMAIN: number = 0xFF00

/**
 * 端侧 VLM Provider：封装 LlamaEngine 为 chatRaw 兼容接口。
 *
 * KV Cache 复用策略：
 * - 同一 chunk 内，SystemChunk.buildMessages() 返回的消息数组是前缀稳定的增量追加。
 * - 通过指纹跟踪 system prompt + 动态前缀，若未变化则跳过 fullReset，
 *   直接 prefillImage + streamUserPrompt，复用上一轮的 KV cache。
 * - 若指纹变化（chunk 边界、摘要更新等），则 fullReset + 重新 processSystemPrompt。
 */
export class LocalVlmProvider {
  private context: common.Context
  private engine: LlamaEngine | null = null
  private modelLoaded: boolean = false

  // KV cache 复用跟踪
  private systemPromptFingerprint: string = ''
  private initialized: boolean = false

  constructor(context: common.Context) {
    this.context = context
  }

  /**
   * 初始化引擎并加载 MiniCPM-V-4.6 模型。
   * 需在 chatRaw 之前调用。
   */
  async init(): Promise<void> {
    this.engine = LlamaEngine.getInstance(this.context)

    // 选择 MiniCPM-V-4.6 instruct
    const model = findModelById('minicpm-v-4_6-instruct')

    // 检查模型文件是否存在
    if (!LlamaEngine.modelsExist(this.context)) {
      throw new Error('模型文件不存在，请先下载模型。GGUF + mmproj 路径: ' +
        LlamaEngine.modelDirFor(this.context, model))
    }

    hilog.info(DOMAIN, TAG, '开始加载端侧 VLM 模型...')
    const modelPath = LlamaEngine.modelPath(this.context)
    const mmprojPath = LlamaEngine.mmprojPath(this.context)
    await this.engine.loadModel(modelPath, mmprojPath)
    this.modelLoaded = true
    hilog.info(DOMAIN, TAG, '端侧 VLM 模型加载完成')
  }

  /**
   * 与 OpenAICompatProvider.chatRaw 签名兼容的端侧推理接口。
   *
   * 接收完整 messages（含 system message），内部通过指纹检测决定是否复用 KV cache。
   */
  async chatRaw(
    messages: OpenAIMessage[],
    model: string,
    options: Record<string, string | number>,
    extraBody?: Record<string, string | number | boolean>
  ): Promise<LLMResponse> {
    if (!this.engine || !this.modelLoaded) {
      throw new Error('模型未加载，请先调用 init()')
    }

    // 1. 提取 system prompt
    let systemPrompt = ''
    let startIdx = 0
    if (messages.length > 0 && messages[0].role === 'system') {
      const c = messages[0].content
      if (typeof c === 'string') {
        systemPrompt = c
      }
      startIdx = 1
    }
    if (systemPrompt === '') {
      systemPrompt = DEFAULT_SYSTEM_PROMPT
    }

    // 2. 提取动态前缀（第一个 user message 中的文本部分，含 long-term memory / Q&A history）
    let dynamicPrefix = ''
    for (let i = startIdx; i < messages.length; i++) {
      if (messages[i].role !== 'user') {
        continue
      }
      const content = messages[i].content
      if (Array.isArray(content)) {
        const parts = content as ContentPart[]
        // 第一个 text part 就是注入的 prefix
        for (let j = 0; j < parts.length; j++) {
          if (parts[j].type === 'text' && parts[j].text !== undefined) {
            dynamicPrefix = parts[j].text as string
            break
          }
        }
      }
      break
    }

    // 3. 找到最后一个 user message
    let lastUserIdx = -1
    for (let i = messages.length - 1; i >= 0; i--) {
      if (messages[i].role === 'user') {
        lastUserIdx = i
        break
      }
    }
    if (lastUserIdx === -1) {
      const result = new LLMResponse()
      result.content = '</silence>'
      result.finishReason = 'stop'
      return result
    }

    // 4. 从最后一个 user message 提取 image 和 text
    const lastMsg = messages[lastUserIdx]
    let imageBuffer: ArrayBuffer | null = null
    let userText = ''
    const content = lastMsg.content
    if (Array.isArray(content)) {
      const parts = content as ContentPart[]
      for (let i = 0; i < parts.length; i++) {
        const part = parts[i]
        if (part.type === 'image_url') {
          const imgUrl = part.image_url
          if (imgUrl !== undefined) {
            imageBuffer = this.base64ToArrayBuffer(imgUrl.url)
          }
        } else if (part.type === 'text') {
          const textVal = part.text
          if (textVal !== undefined) {
            userText += textVal
          }
        }
      }
    } else if (typeof content === 'string') {
      userText = content as string
    }

    // 5. 计算指纹（system prompt + 动态前缀）
    const combinedPrompt = dynamicPrefix ? (systemPrompt + '\n\n' + dynamicPrefix) : systemPrompt
    const fingerprint = this.hashString(combinedPrompt)

    // 6. 指纹变化或首次调用 → fullReset + processSystemPrompt
    if (fingerprint !== this.systemPromptFingerprint) {
      hilog.info(DOMAIN, TAG, '指纹变化，重建上下文 (old=%{public}s, new=%{public}s)',
        this.systemPromptFingerprint, fingerprint)

      if (this.initialized) {
        await this.engine.clearContext()
      }

      this.systemPromptFingerprint = fingerprint
      this.initialized = true

      try {
        await this.engine.setSystemPrompt(combinedPrompt)
      } catch (e) {
        const errMsg = e instanceof Error ? e.message : String(e)
        hilog.error(DOMAIN, TAG, `setSystemPrompt 失败: ${errMsg}`)
        throw new Error(`setSystemPrompt 失败: ${errMsg}`)
      }
    } else {
      hilog.info(DOMAIN, TAG, '指纹未变，复用 KV cache')
    }

    // 7. Prefill image
    if (imageBuffer !== null) {
      try {
        await this.engine.prefillImage(imageBuffer)
      } catch (e) {
        const errMsg = e instanceof Error ? e.message : String(e)
        hilog.error(DOMAIN, TAG, `prefillImage 失败: ${errMsg}`)
        throw new Error(`prefillImage 失败: ${errMsg}`)
      }
    }

    // 8. Stream user prompt → 生成
    if (userText.trim() === '') {
      userText = ' '
    }

    const maxTokens = options['max_tokens'] !== undefined
      ? options['max_tokens'] as number
      : MAIN_MAX_TOKENS

    hilog.info(DOMAIN, TAG, '开始生成, maxTokens=%{public}d, userText长度=%{public}d',
      maxTokens, userText.length)

    const stream: TokenStream = this.engine.sendUserPrompt(userText, maxTokens)
    let generatedText = ''

    while (true) {
      let chunk: TokenChunk
      try {
        chunk = await stream.next()
      } catch (e) {
        const errMsg = e instanceof Error ? e.message : String(e)
        hilog.error(DOMAIN, TAG, `stream.next 失败: ${errMsg}`)
        throw new Error(`stream.next 失败: ${errMsg}`)
      }
      if (chunk.done) {
        break
      }
      generatedText += chunk.value
    }

    hilog.info(DOMAIN, TAG, '生成完成, 长度=%{public}d', generatedText.length)

    // 9. 返回 LLMResponse
    const result = new LLMResponse()
    result.content = generatedText
    result.finishReason = 'stop'
    return result
  }

  /**
   * 释放引擎资源。
   */
  async destroy(): Promise<void> {
    if (this.engine) {
      this.engine.destroy()
    }
  }

  // ------------------------------------------------------------------
  // 内部工具
  // ------------------------------------------------------------------

  /**
   * 将 data:image/xxx;base64,{data} 转换为 ArrayBuffer。
   */
  private base64ToArrayBuffer(dataUrl: string): ArrayBuffer {
    const commaIdx = dataUrl.indexOf(',')
    const base64Str = commaIdx >= 0 ? dataUrl.substring(commaIdx + 1) : dataUrl
    const base64Helper = new util.Base64Helper()
    const bytes: Uint8Array = base64Helper.decodeSync(base64Str)
    // 复制到独立的 ArrayBuffer，避免 view 的 byteOffset 问题
    const ab = new ArrayBuffer(bytes.byteLength)
    const view = new Uint8Array(ab)
    for (let i = 0; i < bytes.byteLength; i++) {
      view[i] = bytes[i]
    }
    return ab
  }

  /**
   * 简单字符串哈希，用于指纹计算。
   */
  private hashString(s: string): string {
    let hash = 0
    for (let i = 0; i < s.length; i++) {
      const ch = s.charCodeAt(i)
      hash = ((hash << 5) - hash) + ch
      hash = hash & 0x7FFFFFFF
    }
    return hash.toString()
  }
}
