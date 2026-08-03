import http from '@ohos.net.http'
import { LLMResponse, OpenAIMessage, ContentPart, UsageInfo } from '../openaiFeature/ProtocolTypes'

// askecho Agent API 请求体（ChatCompletionRequest）
// content 与 OpenAI 一致：string 或 ContentPart[]（多模态）
interface AgentMessage {
  role: string
  content: string | ContentPart[]
}

interface AgentRequestBody {
  bot_id: string
  messages: AgentMessage[]
  stream: boolean
}

// 非流式响应体（ChatCompletionResponse）
interface ResponseMessage {
  role?: string
  content?: string
}

interface ResponseChoice {
  message?: ResponseMessage
  finish_reason?: string
  index?: number
}

interface ResponseUsage {
  prompt_tokens?: number
  completion_tokens?: number
  total_tokens?: number
}

interface AgentResponse {
  id?: string
  object?: string
  choices?: ResponseChoice[]
  created?: number
  usage?: ResponseUsage
}

/**
 * askecho Agent 协议 Provider（APIKey 方式）。
 * 非流式调用 stream=false，直接透传 OpenAIMessage[]（含文本、图像等多模态内容）。
 * 与 OpenAICompatProvider.chatRaw 签名完全兼容，可无缝替换。
 */
export class AgentProvider {
  private apiKey: string
  private host: string = 'open.feedcoopapi.com'
  private path: string = '/agent_api/agent/chat/completion'
  private botId: string
  private systemPrompt: string | null = null

  constructor(apiKey: string, botId: string, systemPrompt?: string) {
    this.apiKey = apiKey
    this.botId = botId
    if (systemPrompt !== undefined) {
      this.systemPrompt = systemPrompt
    }
  }

  setSystemPrompt(prompt: string): void {
    this.systemPrompt = prompt
  }

  setBotId(botId: string): void {
    this.botId = botId
  }

  async chatRaw(
    messages: OpenAIMessage[],
    model: string,
    options: Record<string, string | number>,
    extraBody?: Record<string, string | number | boolean>
  ): Promise<LLMResponse> {
    const body = this.buildRequestBody(messages)
    const url = `https://${this.host}${this.path}`
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'Authorization': `Bearer ${this.apiKey}`
    }

    try {
      const httpRequest = http.createHttp()
      const response = await httpRequest.request(url, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(body),
        connectTimeout: 120000,
        readTimeout: 120000
      })

      httpRequest.destroy()

      if (response.responseCode !== 200) {
        throw new Error(`API request failed: ${response.responseCode}, ${response.result}`)
      }

      const responseBody = response.result as string
      return this.parseResponse(responseBody)
    } catch (error) {
      throw new Error(`Request failed: ${error}`)
    }
  }

  private buildRequestBody(messages: OpenAIMessage[]): AgentRequestBody {
    const agentMessages: AgentMessage[] = []

    if (this.systemPrompt !== null) {
      const sysMsg: AgentMessage = { role: 'system', content: this.systemPrompt }
      agentMessages.push(sysMsg)
    }

    for (let i = 0; i < messages.length; i++) {
      const msg = messages[i]
      const agentMsg: AgentMessage = { role: msg.role, content: msg.content }
      agentMessages.push(agentMsg)
    }

    const body: AgentRequestBody = {
      bot_id: this.botId,
      messages: agentMessages,
      stream: false
    }
    return body
  }

  // 解析非流式响应，直接读取 choices[0].message.content
  private parseResponse(body: string): LLMResponse {
    const result = new LLMResponse()

    try {
      const resp = JSON.parse(body) as AgentResponse

      if (resp.choices && resp.choices.length > 0) {
        const choice = resp.choices[0]
        if (choice.message && choice.message.content) {
          result.content = choice.message.content
        }
        result.finishReason = choice.finish_reason || 'stop'
      } else {
        result.content = ''
        result.finishReason = 'stop'
      }

      if (resp.usage) {
        const usage = new UsageInfo()
        usage.promptTokens = resp.usage.prompt_tokens || 0
        usage.completionTokens = resp.usage.completion_tokens || 0
        usage.totalTokens = resp.usage.total_tokens || 0
        result.usage = usage
      }
    } catch (error) {
      result.content = ''
      result.finishReason = 'error'
    }

    return result
  }
}
