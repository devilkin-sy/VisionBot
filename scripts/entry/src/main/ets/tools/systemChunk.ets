import hilog from '@ohos.hilog';
import { OpenAICompatProvider } from './OpenAICompatProvider'
import { OpenAIMessage, ContentPart, ImageUrl, LLMResponse } from '../openaiFeature/ProtocolTypes'
import { ImageContent } from '../openaiFeature/ChatMessage'
import {
  replaceAll,
  USER_QUERY_HEADER_ZH,
  VIDEO_HISTORY_HEADER_ZH,
  QA_HISTORY_HEADER_ZH,
  QA_QUERY_LABEL_ZH,
  QA_RESPONSE_LABEL_ZH,
  DEFAULT_SYSTEM_PROMPT,
  CHUNK_SIZE,
  COMPRESS_EVERY_N_CHUNKS,
  MAX_PIXELS,
  MAIN_MAX_TOKENS,
  MAIN_TEMPERATURE,
  MAIN_TOP_P,
  MAIN_TOP_K,
  MAIN_REPETITION_PENALTY,
  MAIN_PRESENCE_PENALTY,
  MID_TERM_MAX_TOKENS,
  MID_TERM_TEMPERATURE,
  MID_TERM_TOP_P,
  LONG_TERM_MAX_TOKENS,
  LONG_TERM_TEMPERATURE,
  LONG_TERM_TOP_P,
  LONG_TERM_MEMORY_WINDOW,
  KEY_FRAMES_PER_CHUNK,
  PROMPT_PHASE_SECONDS,
  ASYNC_SUMMARY_LEAD_FRAMES,
  DETAILED_SUMMARY_PROMPT_TEMPLATE,
  BATCH_COMPRESS_PROMPT_TEMPLATE,
  EMPTY_CHUNK_SUMMARY_TEMPLATE
} from './systemChunkConstants'

const TAG: string = 'systemChunk';
const DOMAIN: number = 0xFF00;

// ========== 数据结构 ==========

class ResponseRecord {
  timeRange: string = ''
  payload: string = ''
}

class QAEntry {
  queryTime: string = ''
  query: string = ''
  responses: ResponseRecord[] = []
  archivedInChunk: number = 0
}

class MidTermEntry {
  chunkIndex: number = 0
  frameRange: string = ''
  summaryText: string = ''
  frameCount: number = 0
  keyFrameCount: number = 0
  compressedToLongTerm: boolean = false
}

class CurrentChunk {
  messages: OpenAIMessage[] = []
  responseRecords: ResponseRecord[] = []
  frameTimeRanges: string[] = []
  frameCount: number = 0
  turnCount: number = 0
}

class KeyFrame {
  path: string = ''                // data URL 格式
  sourceTimeRange: string = ''
  timeRange: string = ''
  frameIndex: number = 0
  rangeStartIndex: number = 0
  rangeEndIndex: number = 0
}

class AsyncSummaryJob {
  summaryIndex: number = 0
  submittedTurnCount: number = 0
  requiredTurnCount: number = 0
  promise: Promise<MidTermEntry> | null = null
  done: boolean = false
  result: MidTermEntry | null = null
}

class LongTermHistoryEntry {
  batchIndex: number = 0
  compressedText: string = ''
  frameRange: string = ''
}

// ========== SystemChunk 数据中心 ==========

export class SystemChunk {
  // ----- 当前 chunk 状态 -----
  private currentChunk: CurrentChunk = new CurrentChunk()

  // ----- 跨 chunk 记忆 -----
  private longTermMemory: string = ''
  private longTermHistory: LongTermHistoryEntry[] = []
  private qaHistory: QAEntry[] = []
  private midTermSummaries: MidTermEntry[] = []

  // ----- 当前 query 状态 -----
  private currentQueryText: string | null = null
  private queryStartTime: string | null = null
  private queryInCurrentChunk: boolean = false

  // ----- pending QA 归档 -----
  private pendingOldQuery: string | null = null
  private pendingOldStartTime: string | null = null

  // ----- 全局计数器 -----
  private chunkIndex: number = 0
  private frameCount: number = 0
  private turnCount: number = 0
  private longTermCompressionNextIndex: number = 0

  // ----- summary provider（数据中心内部持有）-----
  private summaryProvider: OpenAICompatProvider
  private summaryModel: string
  private longTermModel: string

  // ----- 异步 summary 追踪 -----
  private inFlightSummary: Promise<void> | null = null

  // ----- async_summary carry 机制状态 -----
  private asyncSummarySegment: CurrentChunk = new CurrentChunk()
  private asyncNextSummaryTargetTurns: number = 0
  private asyncNextSummaryIndex: number = 1
  private asyncPendingJobs: AsyncSummaryJob[] = []

  constructor(
    summaryProvider: OpenAICompatProvider,
    summaryModel: string,
    longTermModel: string
  ) {
    this.summaryProvider = summaryProvider
    this.summaryModel = summaryModel
    this.longTermModel = longTermModel
  }

  // ================================================================
  //  写接口（主程序 -> 数据中心）
  // ================================================================

  /**
   * 每帧拍照后调用。queryText 可选（ASR 有文字时传入）。
   * 同步返回；内部若检测到 chunk 满，会 fire-and-forget 异步 summary。
   */
  appendFrame(image: ImageContent, timeRange: string, queryText?: string): void {
    // 1. query 状态更新
    this.updateQueryState(queryText, timeRange)

    // 2. 执行 pending QA 归档
    this.executePendingQAArchive()

    // 3. chunk 满检测
    if (this.currentChunk.turnCount >= CHUNK_SIZE) {
      if (ASYNC_SUMMARY_LEAD_FRAMES > 0) {
        this.handleChunkFullWithCarry()
      } else {
        this.archiveCurrentChunkResponses(Infinity)
        this.flushChunkAsync()
        this.currentChunk = new CurrentChunk()
      }
      this.chunkIndex++
      this.queryInCurrentChunk = queryText !== undefined && queryText !== ''
    }

    // 4. 追加帧数据到 currentChunk
    this.frameCount++
    this.currentChunk.frameCount++
    this.currentChunk.frameTimeRanges.push(timeRange)
    this.turnCount++
    this.currentChunk.turnCount++

    // 5. 构建 user message 并追加到 currentChunk
    const userMessage = this.buildInternalUserMessage(timeRange, image, queryText)
    this.currentChunk.messages.push(userMessage)

    // 6. 追加到 asyncSummarySegment（共享 message 引用，避免图像数据冗余拷贝）
    if (ASYNC_SUMMARY_LEAD_FRAMES > 0) {
      this.asyncSummarySegment.frameCount++
      this.asyncSummarySegment.turnCount++
      this.asyncSummarySegment.frameTimeRanges.push(timeRange)
      this.asyncSummarySegment.messages.push(userMessage)
    }
    hilog.info(DOMAIN, TAG, `第${timeRange}秒信息更新完成`)
  }

  /**
   * VL 模型返回后调用。rawText 是模型原始输出。
   * 内部完成 normalize + extract_response_payload + 追加 assistant message。
   */
  appendAssistantResponse(rawText: string, timeRange: string): void {
    const generatedText = this.normalizeModelOutput(rawText)
    const payload = this.extractResponsePayload(generatedText)

    if (payload !== null && this.currentQueryText !== null) {
      const record = new ResponseRecord()
      record.timeRange = timeRange
      record.payload = payload
      this.currentChunk.responseRecords.push(record)
    }

    const assistantMsg = new OpenAIMessage()
    assistantMsg.role = 'assistant'
    assistantMsg.content = generatedText
    this.currentChunk.messages.push(assistantMsg)

    // 追加到 asyncSummarySegment 并检查是否提交 async summary（共享引用）
    if (ASYNC_SUMMARY_LEAD_FRAMES > 0) {
      this.asyncSummarySegment.messages.push(assistantMsg)
      this.submitAsyncSummaryIfNeeded()
    }
  }

  // ================================================================
  //  读接口（数据中心 -> 主程序）
  // ================================================================

  /**
   * 组装完整 prompt（同步，纯内存操作）。
   * 返回 OpenAIMessage[]，可直接传给 OpenAICompatProvider.chatRaw()。
   * 包含开头的 system message（DEFAULT_SYSTEM_PROMPT）。
   */
  buildMessages(): OpenAIMessage[] {
    const staticContent = this.buildStaticSystemContent()
    const injectQuery = this.queryInCurrentChunk ? null : this.currentQueryText
    const dynamicContent = this.buildDynamicSystemContent(injectQuery)

    let prefixContent = ''
    if (staticContent && dynamicContent) {
      prefixContent = staticContent + '\n\n' + dynamicContent
    } else if (staticContent) {
      prefixContent = staticContent
    } else if (dynamicContent) {
      prefixContent = dynamicContent
    }

    // 深拷贝 currentChunk.messages
    const allMessages: OpenAIMessage[] = []
    for (let i = 0; i < this.currentChunk.messages.length; i++) {
      const msg = this.currentChunk.messages[i]
      const copy = new OpenAIMessage()
      copy.role = msg.role
      // 深拷贝 content（ContentPart[] 需要独立副本，避免 prefix 注入污染原始数据）
      const content = msg.content
      if (typeof content === 'string') {
        copy.content = content
      } else if (Array.isArray(content)) {
        const partsCopy: ContentPart[] = []
        for (let j = 0; j < content.length; j++) {
          const part = content[j]
          const partCopy = new ContentPart()
          partCopy.type = part.type
          if (part.text !== undefined) {
            partCopy.text = part.text
          }
          if (part.image_url !== undefined) {
            const urlCopy = new ImageUrl()
            urlCopy.url = part.image_url.url
            partCopy.image_url = urlCopy
          }
          partsCopy.push(partCopy)
        }
        copy.content = partsCopy
      } else {
        copy.content = ''
      }
      allMessages.push(copy)
    }

    // prefix 注入到第一个 user message 的 content 最前面
    if (prefixContent) {
      for (let i = 0; i < allMessages.length; i++) {
        if (allMessages[i].role !== 'user') {
          continue
        }
        const content = allMessages[i].content
        if (Array.isArray(content)) {
          const prefixPart = new ContentPart()
          prefixPart.type = 'text'
          prefixPart.text = prefixContent
          allMessages[i].content = [prefixPart].concat(content as ContentPart[])
        } else if (typeof content === 'string') {
          allMessages[i].content = prefixContent + '\n\n' + content
        }
        break
      }
    }

    // 构建最终 messages（含 system message）
    const systemMsg = new OpenAIMessage()
    systemMsg.role = 'system'
    systemMsg.content = DEFAULT_SYSTEM_PROMPT

    return [systemMsg].concat(allMessages)
  }

  /**
   * VL 调用前可选 await，等待 in-flight summary 完成。
   */
  async prepareForInference(): Promise<void> {
    // 提交已完成的 async summary jobs（非阻塞 + 等待 required）
    while (this.asyncPendingJobs.length > 0) {
      const job = this.asyncPendingJobs[0]

      if (!job.done) {
        // 检查是否 required（应在此 turn 前完成）
        if (job.requiredTurnCount > this.turnCount) {
          break // 尚未 required，跳过
        }
        // required 但未完成 -> 等待
        this.asyncPendingJobs.shift()
        try {
          if (job.promise !== null) {
            const entry = await job.promise
            this.midTermSummaries.push(entry)
            hilog.info(DOMAIN, TAG,
              `committed async mid-summary ${job.summaryIndex} (awaited in prepareForInference)`)
          }
        } catch (e) {
          hilog.error(DOMAIN, TAG, `prepareForInference await job failed: ${e}`)
        }
        if (this.midTermSummaries.length >= COMPRESS_EVERY_N_CHUNKS) {
          await this.compressMidTerms()
        }
        continue
      }

      // 已完成 -> 提交
      this.asyncPendingJobs.shift()
      if (job.result !== null) {
        this.midTermSummaries.push(job.result)
        hilog.info(DOMAIN, TAG,
          `committed async mid-summary ${job.summaryIndex} (non-blocking)`)
      }
      if (this.midTermSummaries.length >= COMPRESS_EVERY_N_CHUNKS) {
        await this.compressMidTerms()
      }
    }

    // 等待 in-flight summary（chunk flush 的 commitJobs）
    if (this.inFlightSummary !== null) {
      try {
        await this.inFlightSummary
      } catch (e) {
        hilog.error(DOMAIN, TAG, `prepareForInference await inFlightSummary failed: ${e}`)
      }
    }
  }

  /**
   * 当前是否有 query（供主程序判断是否 force_silence，跳过 VL 调用）。
   */
  hasCurrentQuery(): boolean {
    return this.currentQueryText !== null && this.currentQueryText !== ''
  }

  /**
   * chunk 进度 0-1。
   */
  getChunkFillRatio(): number {
    return this.currentChunk.turnCount / CHUNK_SIZE
  }

  /**
   * 是否有 summary 正在进行。
   */
  isCompressionInProgress(): boolean {
    return this.inFlightSummary !== null
  }

  // ================================================================
  //  内部：query 状态管理
  // ================================================================

  private updateQueryState(queryText: string | undefined, timeRange: string): void {
    if (queryText === undefined) {
      return
    }
    const normalized = queryText.trim()
    if (normalized === '') {
      return
    }

    if (this.currentQueryText === null) {
      this.currentQueryText = normalized
      this.queryStartTime = timeRange
      this.queryInCurrentChunk = true
      return
    }

    if (normalized !== this.currentQueryText) {
      this.pendingOldQuery = this.currentQueryText
      this.pendingOldStartTime = this.queryStartTime
      this.currentQueryText = normalized
      this.queryStartTime = timeRange
      this.queryInCurrentChunk = true
    }
  }

  private executePendingQAArchive(): void {
    if (this.pendingOldQuery === null) {
      return
    }
    this.archiveChunkResponseRecords(
      this.pendingOldQuery,
      this.pendingOldStartTime,
      this.chunkIndex
    )
    this.currentChunk.responseRecords = []
    this.pendingOldQuery = null
    this.pendingOldStartTime = null
  }

  // ================================================================
  //  内部：QA 归档
  // ================================================================

  private archiveCurrentChunkResponses(beforeTimeSec: number = Infinity): void {
    if (this.currentChunk.responseRecords.length === 0 || this.currentQueryText === null) {
      return
    }
    this.archiveChunkResponseRecords(
      this.currentQueryText,
      this.queryStartTime,
      this.chunkIndex,
      beforeTimeSec
    )
  }

  private archiveChunkResponseRecords(
    queryText: string,
    queryStartTime: string | null,
    chunkIndex: number,
    beforeTimeSec: number = Infinity
  ): void {
    if (this.currentChunk.responseRecords.length === 0) {
      return
    }
    const queryStartSec = this.parseStartSecond(queryStartTime)

    const validRecords: ResponseRecord[] = []
    for (let i = 0; i < this.currentChunk.responseRecords.length; i++) {
      const record = this.currentChunk.responseRecords[i]
      const recordSec = this.parseStartSecond(record.timeRange)
      if (queryStartSec <= recordSec && recordSec < beforeTimeSec) {
        validRecords.push(record)
      }
    }

    if (validRecords.length === 0) {
      return
    }

    // 查找已有的同 query entry
    let existing: QAEntry | null = null
    for (let i = 0; i < this.qaHistory.length; i++) {
      const entry = this.qaHistory[i]
      if (
        entry.query === queryText
        && entry.archivedInChunk === chunkIndex
        && entry.queryTime === queryStartTime
      ) {
        existing = entry
        break
      }
    }

    if (existing !== null) {
      for (let i = 0; i < validRecords.length; i++) {
        existing.responses.push(validRecords[i])
      }
      existing.archivedInChunk = chunkIndex
    } else {
      const newEntry = new QAEntry()
      newEntry.queryTime = queryStartTime !== null ? queryStartTime : 'N/A'
      newEntry.query = queryText
      newEntry.responses = validRecords
      newEntry.archivedInChunk = chunkIndex
      this.qaHistory.push(newEntry)
    }
  }

  // ================================================================
  //  内部：prompt 组装
  // ================================================================

  private buildInternalUserMessage(
    timeRange: string,
    image: ImageContent,
    queryText?: string
  ): OpenAIMessage {
    const contentParts: ContentPart[] = []

    if (queryText && queryText.trim() !== '') {
      const queryPart = new ContentPart()
      queryPart.type = 'text'
      queryPart.text = USER_QUERY_HEADER_ZH + '\n' + queryText
      contentParts.push(queryPart)
    }

    const timePart = new ContentPart()
    timePart.type = 'text'
    timePart.text = `<${timeRange}>`
    contentParts.push(timePart)

    const imagePart = new ContentPart()
    imagePart.type = 'image_url'
    const imageUrl = new ImageUrl()
    imageUrl.url = `data:${image.mime};base64,${image.url}`
    imagePart.image_url = imageUrl
    contentParts.push(imagePart)

    const message = new OpenAIMessage()
    message.role = 'user'
    message.content = contentParts
    return message
  }

  private buildStaticSystemContent(): string {
    const sections: string[] = []

    const historyParts: string[] = []
    if (this.longTermMemory) {
      historyParts.push(this.longTermMemory)
    }
    for (let i = 0; i < this.midTermSummaries.length; i++) {
      const entry = this.midTermSummaries[i]
      historyParts.push(`<${entry.frameRange}>\n${entry.summaryText}`)
    }

    if (historyParts.length > 0) {
      sections.push(VIDEO_HISTORY_HEADER_ZH + historyParts.join('\n\n'))
    }

    return sections.length > 0 ? sections.join('\n\n') : ''
  }

  private buildDynamicSystemContent(injectQuery: string | null): string {
    const sections: string[] = []

    // Q&A History（只包含 archivedInChunk < 当前 chunkIndex 的条目）
    if (this.qaHistory.length > 0) {
      const qaEntries: QAEntry[] = []
      for (let i = 0; i < this.qaHistory.length; i++) {
        if (this.qaHistory[i].archivedInChunk < this.chunkIndex) {
          qaEntries.push(this.qaHistory[i])
        }
      }

      if (qaEntries.length > 0) {
        const qaLines: string[] = []
        for (let idx = 0; idx < qaEntries.length; idx++) {
          const entry = qaEntries[idx]
          const qTime = entry.queryTime || 'N/A'
          const parts: string[] = []
          parts.push(`#${idx + 1} [${QA_QUERY_LABEL_ZH}@${qTime}] ${entry.query}`)
          for (let r = 0; r < entry.responses.length; r++) {
            const resp = entry.responses[r]
            parts.push(`[${QA_RESPONSE_LABEL_ZH}@${resp.timeRange}] ${resp.payload}`)
          }
          qaLines.push(parts.join('\n'))
        }
        sections.push(QA_HISTORY_HEADER_ZH + qaLines.join('\n'))
      }
    }

    // 当前 query（仅当 query 不在当前 chunk 时注入）
    if (injectQuery) {
      sections.push(USER_QUERY_HEADER_ZH + '\n' + injectQuery.trim())
    }

    return sections.length > 0 ? sections.join('\n\n') : ''
  }

  // ================================================================
  //  内部：模型输出规整
  // ================================================================

  private normalizeModelOutput(text: string): string {
    const raw = (text || '').replace(/\r\n/g, '\n').replace(/\r/g, '\n').trim()
    if (raw === '') {
      return '</silence>'
    }

    const responseIdx = raw.indexOf('</response>')
    const silenceIdx = raw.indexOf('</silence>')

    if (responseIdx !== -1 || silenceIdx !== -1) {
      // 选择最早出现的 marker
      if (silenceIdx !== -1 && (responseIdx === -1 || silenceIdx < responseIdx)) {
        return '</silence>'
      }
      // response marker
      const afterMarker = raw.substring(responseIdx + '</response>'.length).trim()
      if (afterMarker === '') {
        return '</response>'
      }
      const lines = afterMarker.split('\n')
      const firstLine = lines[0].split(/\s+/).filter((s: string) => s !== '').join(' ')
      return firstLine !== '' ? `</response> ${firstLine}` : '</response>'
    }

    // 没有 marker，取第一行作为 response
    const lines = raw.split('\n')
    const firstLine = lines[0].split(/\s+/).filter((s: string) => s !== '').join(' ')
    return firstLine !== '' ? `</response> ${firstLine}` : '</silence>'
  }

  private extractResponsePayload(text: string): string | null {
    const normalized = this.normalizeModelOutput(text)
    if (!normalized.startsWith('</response>')) {
      return null
    }
    const payload = normalized.substring('</response>'.length).trim()
    return payload !== '' ? payload : null
  }

  // ================================================================
  //  内部：chunk flush 与记忆压缩
  // ================================================================

  private flushChunkAsync(): void {
    const snapshot = this.cloneChunk(this.currentChunk)
    this.inFlightSummary = this.doFlushChunk(snapshot, this.chunkIndex)
  }

  private cloneChunk(chunk: CurrentChunk): CurrentChunk {
    const snapshot = new CurrentChunk()
    snapshot.frameCount = chunk.frameCount
    snapshot.turnCount = chunk.turnCount

    for (let i = 0; i < chunk.messages.length; i++) {
      snapshot.messages.push(chunk.messages[i])
    }
    for (let i = 0; i < chunk.frameTimeRanges.length; i++) {
      snapshot.frameTimeRanges.push(chunk.frameTimeRanges[i])
    }
    for (let i = 0; i < chunk.responseRecords.length; i++) {
      const src = chunk.responseRecords[i]
      const rec = new ResponseRecord()
      rec.timeRange = src.timeRange
      rec.payload = src.payload
      snapshot.responseRecords.push(rec)
    }

    return snapshot
  }

  private async buildMidTermSummaryEntry(
    snapshot: CurrentChunk,
    summaryIndex: number
  ): Promise<MidTermEntry> {
    const frameRange = this.computeChunkFrameRange(snapshot)
    const imagePaths = this.extractImagePathsFromMessages(snapshot.messages)
    const keyFrames = this.selectKeyFrames(
      imagePaths,
      snapshot.frameTimeRanges
    )

    const summaryText = await this.generateDetailedSummary(
      summaryIndex,
      frameRange,
      keyFrames,
      snapshot.frameCount,
      this.currentQueryText !== null ? this.currentQueryText : ''
    )

    const entry = new MidTermEntry()
    entry.chunkIndex = summaryIndex
    entry.frameRange = frameRange
    entry.summaryText = summaryText
    entry.frameCount = snapshot.frameCount
    entry.keyFrameCount = keyFrames.length
    entry.compressedToLongTerm = false
    return entry
  }

  private async doFlushChunk(snapshot: CurrentChunk, chunkIndex: number): Promise<void> {
    try {
      if (snapshot.frameCount <= 0) {
        return
      }

      const entry = await this.buildMidTermSummaryEntry(snapshot, chunkIndex)
      this.midTermSummaries.push(entry)

      hilog.info(
        DOMAIN, TAG,
        `mid-summary chunk=${chunkIndex} range=${entry.frameRange} (${this.midTermSummaries.length}/${COMPRESS_EVERY_N_CHUNKS} buffered)`
      )

      if (this.midTermSummaries.length >= COMPRESS_EVERY_N_CHUNKS) {
        await this.compressMidTerms()
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, `doFlushChunk failed: ${e}`)
    } finally {
      this.inFlightSummary = null
    }
  }

  // ================================================================
  //  内部：async_summary carry 机制
  // ================================================================

  private handleChunkFullWithCarry(): void {
    // 计算 carry 分界点（asyncSummarySegment 第一帧的时间）
    const qa_cutoff: number = this.asyncSummarySegment.frameTimeRanges.length > 0
      ? this.parseStartSecond(this.asyncSummarySegment.frameTimeRanges[0])
      : Infinity

    // 归档 cutoff 之前的 response records
    this.archiveCurrentChunkResponses(qa_cutoff)

    // 收集 carry response records（>= qa_cutoff）
    const carryResponseRecords: ResponseRecord[] = []
    for (let i = 0; i < this.currentChunk.responseRecords.length; i++) {
      const record = this.currentChunk.responseRecords[i]
      if (this.parseStartSecond(record.timeRange) >= qa_cutoff) {
        carryResponseRecords.push(record)
      }
    }

    // 将 pending jobs 移至 inFlightSummary 进行 commit
    const jobsToCommit = this.asyncPendingJobs
    this.asyncPendingJobs = []
    this.inFlightSummary = this.commitJobs(jobsToCommit)

    // 深拷贝 asyncSummarySegment 作为新 currentChunk
    // （对齐 JoyAI: carry = copy.deepcopy(state.async_summary_segment)）
    const carriedChunk = this.cloneChunk(this.asyncSummarySegment)
    // 重置计数器（对齐 JoyAI: carry["frame_count"] = 0; carry["turn_count"] = 0）
    carriedChunk.frameCount = 0
    carriedChunk.turnCount = 0
    carriedChunk.responseRecords = carryResponseRecords
    this.currentChunk = carriedChunk
    // asyncSummarySegment 不重置，保留原有内容继续累积
    // （对齐 JoyAI: state.async_summary_segment 不修改，未 summary 的帧保留到下次提交）
  }

  private async commitJobs(jobs: AsyncSummaryJob[]): Promise<void> {
    try {
      for (let i = 0; i < jobs.length; i++) {
        const job = jobs[i]
        try {
          if (job.promise !== null) {
            const entry = await job.promise
            this.midTermSummaries.push(entry)
            hilog.info(DOMAIN, TAG,
              `committed async mid-summary ${job.summaryIndex} (in commitJobs)`)
          }
        } catch (e) {
          hilog.error(DOMAIN, TAG, `commitJobs failed: ${e}`)
        }

        if (this.midTermSummaries.length >= COMPRESS_EVERY_N_CHUNKS) {
          await this.compressMidTerms()
        }
      }
    } finally {
      this.inFlightSummary = null
    }
  }

  private submitAsyncSummaryIfNeeded(): void {
    if (ASYNC_SUMMARY_LEAD_FRAMES <= 0) {
      return
    }

    if (this.asyncNextSummaryTargetTurns <= 0) {
      // 首次：在 chunk - lead_frames + 1 时提交
      this.asyncNextSummaryTargetTurns = Math.max(1, CHUNK_SIZE - ASYNC_SUMMARY_LEAD_FRAMES + 1)
    }

    if (this.asyncSummarySegment.turnCount < this.asyncNextSummaryTargetTurns) {
      return
    }

    // 提交 async summary
    const snapshot = this.cloneChunk(this.asyncSummarySegment)
    const summaryIndex = this.asyncNextSummaryIndex
    const requiredTurnCount = this.turnCount + Math.max(0, ASYNC_SUMMARY_LEAD_FRAMES - 1)

    const job = new AsyncSummaryJob()
    job.summaryIndex = summaryIndex
    job.submittedTurnCount = this.turnCount
    job.requiredTurnCount = requiredTurnCount
    job.done = false
    job.result = null

    // 创建 summary promise
    job.promise = this.buildMidTermSummaryEntry(snapshot, summaryIndex)

    // promise 完成时设置 done 标志
    if (job.promise !== null) {
      job.promise.then((entry: MidTermEntry) => {
        job.done = true
        job.result = entry
      }).catch((e: Error) => {
        hilog.error(DOMAIN, TAG, `async summary promise failed: ${e}`)
        job.done = true
        job.result = null
      })
    }

    this.asyncPendingJobs.push(job)

    hilog.info(DOMAIN, TAG,
      `submitted async mid-summary ${summaryIndex} at turn=${this.turnCount} required_by_turn=${requiredTurnCount}`)

    // 重置 asyncSummarySegment
    this.asyncSummarySegment = new CurrentChunk()
    this.asyncNextSummaryIndex++
    this.asyncNextSummaryTargetTurns = Math.max(1, CHUNK_SIZE)
  }

  private async generateDetailedSummary(
    chunkIndex: number,
    frameRange: string,
    keyFrames: KeyFrame[],
    frameCount: number,
    activeQuery: string
  ): Promise<string> {
    if (keyFrames.length === 0) {
      return replaceAll(EMPTY_CHUNK_SUMMARY_TEMPLATE, '{frame_range}', frameRange)
    }

    const lengthInstruction = ''  // mid_term_target_tokens = 0
    let promptText = DETAILED_SUMMARY_PROMPT_TEMPLATE
    promptText = replaceAll(promptText, '{frame_range}', frameRange)
    promptText = replaceAll(promptText, '{chunk_index}', chunkIndex.toString())
    promptText = replaceAll(promptText, '{length_instruction}', lengthInstruction)
    promptText = replaceAll(promptText, '{preferred_time_span}', `${PROMPT_PHASE_SECONDS} seconds`)

    // 构建 content parts: [prompt_text, <time1>, image1, <time2>, image2, ...]
    const contentParts: ContentPart[] = []

    const promptPart = new ContentPart()
    promptPart.type = 'text'
    promptPart.text = promptText
    contentParts.push(promptPart)

    for (let i = 0; i < keyFrames.length; i++) {
      const frame = keyFrames[i]
      const timePart = new ContentPart()
      timePart.type = 'text'
      timePart.text = `<${frame.timeRange}>`
      contentParts.push(timePart)

      const imagePart = new ContentPart()
      imagePart.type = 'image_url'
      const imageUrl = new ImageUrl()
      imageUrl.url = frame.path  // 已经是 data URL
      imagePart.image_url = imageUrl
      contentParts.push(imagePart)
    }

    const userMessage = new OpenAIMessage()
    userMessage.role = 'user'
    userMessage.content = contentParts

    const messages: OpenAIMessage[] = [userMessage]

    const options: Record<string, string | number> = {
      'max_tokens': MID_TERM_MAX_TOKENS,
      'temperature': MID_TERM_TEMPERATURE,
      'top_p': MID_TERM_TOP_P
    }
    hilog.info(DOMAIN, TAG, `获取summary输入${messages}`)
    const response: LLMResponse = await this.summaryProvider.chatRaw(
      messages, this.summaryModel, options
    )
    hilog.info(DOMAIN, TAG, `获取summary结果${response.content}`)
    return response.content
  }

  private async compressMidTerms(): Promise<void> {
    if (this.midTermSummaries.length === 0) {
      return
    }

    const batchIndex = this.longTermCompressionNextIndex
    this.longTermCompressionNextIndex++

    // 计算合并时间范围
    const firstRange = this.midTermSummaries[0].frameRange
    const lastRange = this.midTermSummaries[this.midTermSummaries.length - 1].frameRange
    const firstParts = this.splitFrameRange(firstRange)
    const lastParts = this.splitFrameRange(lastRange)
    const mergedRange = `${firstParts[0]}-${lastParts[1]}`

    // 构建摘要文本
    const summaryParts: string[] = []
    for (let i = 0; i < this.midTermSummaries.length; i++) {
      const entry = this.midTermSummaries[i]
      summaryParts.push(`<${entry.frameRange}>\n${entry.summaryText}`)
    }
    const summariesText = summaryParts.join('\n\n')

    const lengthInstruction = ''  // long_term_target_tokens = 0
    let promptText = BATCH_COMPRESS_PROMPT_TEMPLATE
    promptText = replaceAll(promptText, '{summaries_text}', summariesText)
    promptText = replaceAll(promptText, '{length_instruction}', lengthInstruction)
    promptText = replaceAll(promptText, '{merged_range}', mergedRange)

    const userMessage = new OpenAIMessage()
    userMessage.role = 'user'
    userMessage.content = promptText

    const messages: OpenAIMessage[] = [userMessage]

    const options: Record<string, string | number> = {
      'max_tokens': LONG_TERM_MAX_TOKENS,
      'temperature': LONG_TERM_TEMPERATURE,
      'top_p': LONG_TERM_TOP_P
    }

    const response: LLMResponse = await this.summaryProvider.chatRaw(
      messages, this.longTermModel, options
    )
    hilog.info(DOMAIN, TAG, `获取中期记忆总结${response.content}`)
    const compressedNew = `<${mergedRange}>\n${response.content}`

    // 追加到长期记忆
    if (this.longTermMemory) {
      this.longTermMemory = this.longTermMemory.replace(/\s+$/, '') + '\n\n' + compressedNew
    } else {
      this.longTermMemory = compressedNew
    }

    // 记录本次压缩的单次结果到 longTermHistory
    const historyEntry = new LongTermHistoryEntry()
    historyEntry.batchIndex = batchIndex
    historyEntry.compressedText = compressedNew
    historyEntry.frameRange = mergedRange
    this.longTermHistory.push(historyEntry)

    // 滑动窗口：超出 window 则丢弃最旧块并重建 longTermMemory
    if (LONG_TERM_MEMORY_WINDOW > 0 && this.longTermHistory.length > LONG_TERM_MEMORY_WINDOW) {
      const droppedCount = this.longTermHistory.length - LONG_TERM_MEMORY_WINDOW
      this.longTermHistory.splice(0, droppedCount)
      // 用剩余块重建 longTermMemory
      const remainingParts: string[] = []
      for (let i = 0; i < this.longTermHistory.length; i++) {
        const text = this.longTermHistory[i].compressedText.replace(/\s+$/, '')
        remainingParts.push(text)
      }
      this.longTermMemory = remainingParts.join('\n\n')
      hilog.info(DOMAIN, TAG,
        `long-term window slide: dropped ${droppedCount} old blocks, rebuilt from ${this.longTermHistory.length} blocks`)
    }

    // 标记并清空中期摘要
    for (let i = 0; i < this.midTermSummaries.length; i++) {
      this.midTermSummaries[i].compressedToLongTerm = true
    }
    this.midTermSummaries = []

    hilog.info(
      DOMAIN, TAG,
      `long-term compression batch=${batchIndex} range=${mergedRange} history=${this.longTermHistory.length}/${LONG_TERM_MEMORY_WINDOW}`
    )
  }

  // ================================================================
  //  内部：从 messages 提取图像 data URL（替代冗余的 imagePaths 字段）
  // ================================================================

  private extractImagePathsFromMessages(messages: OpenAIMessage[]): string[] {
    const paths: string[] = []
    for (let i = 0; i < messages.length; i++) {
      const msg = messages[i]
      if (msg.role !== 'user') {
        continue
      }
      const content = msg.content
      if (!Array.isArray(content)) {
        continue
      }
      const parts = content as ContentPart[]
      for (let j = 0; j < parts.length; j++) {
        if (parts[j].type === 'image_url' && parts[j].image_url) {
          paths.push(parts[j].image_url!.url)
        }
      }
    }
    return paths
  }

  // ================================================================
  //  内部：关键帧选择
  // ================================================================

  private selectKeyFrames(
    imagePaths: string[],
    frameTimeRanges: string[]
  ): KeyFrame[] {
    const n = imagePaths.length
    const budget = KEY_FRAMES_PER_CHUNK
    if (n === 0) {
      return []
    }

    let selectedIndices: number[]
    if (budget <= 0 || n <= budget) {
      selectedIndices = []
      for (let i = 0; i < n; i++) {
        selectedIndices.push(i)
      }
    } else {
      const allIndices: number[] = []
      for (let i = 0; i < n; i++) {
        allIndices.push(i)
      }
      selectedIndices = this.sampleSortedIndices(allIndices, budget)
    }

    const keyFrames: KeyFrame[] = []
    for (let pos = 0; pos < selectedIndices.length; pos++) {
      const idx = selectedIndices[pos]
      let leftIdx: number
      let rightIdx: number
      if (pos === 0) {
        leftIdx = 0
      } else {
        leftIdx = Math.floor((selectedIndices[pos - 1] + idx) / 2) + 1
      }
      if (pos === selectedIndices.length - 1) {
        rightIdx = n - 1
      } else {
        rightIdx = Math.floor((idx + selectedIndices[pos + 1]) / 2)
      }
      leftIdx = Math.min(Math.max(leftIdx, 0), n - 1)
      rightIdx = Math.min(Math.max(rightIdx, leftIdx), n - 1)

      const path = imagePaths[idx]
      if (!path.startsWith('data:')) {
        continue
      }

      const sourceTimeRange = idx < frameTimeRanges.length ? frameTimeRanges[idx] : ''
      const keyFrame = new KeyFrame()
      keyFrame.path = path
      keyFrame.sourceTimeRange = sourceTimeRange
      keyFrame.timeRange = this.buildRangeFromFrameIndices(frameTimeRanges, leftIdx, rightIdx)
      keyFrame.frameIndex = idx
      keyFrame.rangeStartIndex = leftIdx
      keyFrame.rangeEndIndex = rightIdx
      keyFrames.push(keyFrame)
    }
    return keyFrames
  }

  private sampleSortedIndices(indices: number[], budget: number): number[] {
    if (budget <= 0 || indices.length === 0) {
      return []
    }
    if (indices.length <= budget) {
      return indices.slice()
    }
    if (budget === 1) {
      return [indices[Math.floor(indices.length / 2)]]
    }

    const selectedPositions: number[] = []
    let lastPos = -1
    const total = indices.length
    for (let slot = 0; slot < budget; slot++) {
      let target = Math.round(slot * (total - 1) / (budget - 1))
      target = Math.max(target, lastPos + 1)
      const maxAllowed = total - (budget - slot)
      target = Math.min(target, maxAllowed)
      selectedPositions.push(target)
      lastPos = target
    }

    const result: number[] = []
    for (let i = 0; i < selectedPositions.length; i++) {
      result.push(indices[selectedPositions[i]])
    }
    return result
  }

  // ================================================================
  //  内部：时间工具
  // ================================================================

  private computeChunkFrameRange(chunk: CurrentChunk): string {
    const ranges: string[] = []
    for (let i = 0; i < chunk.frameTimeRanges.length; i++) {
      const r = chunk.frameTimeRanges[i].trim()
      if (r !== '') {
        ranges.push(r)
      }
    }
    if (ranges.length > 0) {
      if (ranges.length === 1) {
        return ranges[0]
      }
      return `${ranges[0]} ~ ${ranges[ranges.length - 1]}`
    }
    return 'unknown'
  }

  private buildRangeFromFrameIndices(
    frameTimeRanges: string[],
    startIdx: number,
    endIdx: number
  ): string {
    let startValue = startIdx
    let endValue = endIdx + 1

    if (startIdx < frameTimeRanges.length) {
      const parsed = this.parseTimeValue(frameTimeRanges[startIdx])
      if (parsed !== null) {
        startValue = parsed
      }
    }
    if (endIdx < frameTimeRanges.length) {
      const parsed = this.parseTimeValue(frameTimeRanges[endIdx])
      if (parsed !== null) {
        endValue = parsed
      }
    }

    if (endValue <= startValue) {
      endValue = startValue + 1.0
    }

    return `${this.formatTimeValue(startValue)}-${this.formatTimeValue(endValue)}`
  }

  private parseTimeValue(text: string): number | null {
    if (!text) {
      return null
    }
    let value = text.trim()
    if (value.endsWith('seconds')) {
      value = value.substring(0, value.length - 7).trim()
    } else if (value.endsWith('second')) {
      value = value.substring(0, value.length - 6).trim()
    } else if (value.endsWith('s')) {
      value = value.substring(0, value.length - 1).trim()
    }
    const result = parseFloat(value)
    return isNaN(result) ? null : result
  }

  private formatTimeValue(value: number): string {
    if (Math.abs(value - Math.round(value)) < 1e-6) {
      return `${Math.round(value)}s`
    }
    let str = value.toFixed(3)
    str = str.replace(/0+$/, '')
    str = str.replace(/\.$/, '')
    return `${str}s`
  }

  private splitFrameRange(frameRange: string): string[] {
    if (frameRange.indexOf(' ~ ') !== -1) {
      const parts = frameRange.split(' ~ ', 2)
      return [parts[0].trim(), parts[1].trim()]
    }
    if (frameRange.indexOf('-') !== -1) {
      const parts = frameRange.split('-', 2)
      return [parts[0].trim(), parts[1].trim()]
    }
    return [frameRange.trim(), frameRange.trim()]
  }

  private parseStartSecond(timeRange: string | null): number {
    if (!timeRange) {
      return -1.0
    }
    const parts = timeRange.split(/\s*(?:-|~)\s*/, 2)
    let start = parts[0].trim()
    start = start.replace(/\s*seconds?$/, '').trim()
    if (start.endsWith('s')) {
      start = start.substring(0, start.length - 1)
    }
    const result = parseFloat(start)
    return isNaN(result) ? -1.0 : result
  }
}
