import http from '@ohos.net.http'
import { LLMResponse, Message, ToolDefinition, RequestBody, OpenAIMessage, APIResponse, APIResponseChoice, APIResponseMessage, ContentPart, ImageUrl, UsageInfo, ThinkingConfig, ReasoningConfig, InputContent, InputMediaContent, JSONResponse, ResponseItem, ResponseOutputContent, APIUsage, ResponseMessage, ResponseReasoning } from '../openaiFeature/ProtocolTypes'

const TAG: string = 'OpenAICompatProvider';
const DOMAIN: number = 0xFF00;

export class OpenAICompatProvider {
  private apiKey: string
  private apiBase: string
  private maxTokensField: string = ''
  private useResponsesAPI: boolean = false
  private previousResponseId: string | null = null
  private enableThinking: boolean = true
  private systemPrompt: string | null = null

  constructor(apiKey: string, apiBase: string, systemPrompt?: string) {
    this.apiKey = apiKey
    this.apiBase = apiBase.endsWith('/') ? apiBase.slice(0, -1) : apiBase
    if (systemPrompt !== undefined) {
      this.systemPrompt = systemPrompt
    }
  }

  setMaxTokensField(field: string): void {
    this.maxTokensField = field
  }

  setUseResponsesAPI(use: boolean): void {
    this.useResponsesAPI = use
  }

  setPreviousResponseId(id: string | null): void {
    this.previousResponseId = id
  }

  getPreviousResponseId(): string | null {
    return this.previousResponseId
  }

  setEnableThinking(enable: boolean): void {
    this.enableThinking = enable
  }

  async chat(
    messages: Message[],
    tools: ToolDefinition[],
    model: string,
    options: Record<string, string | number>
  ): Promise<LLMResponse> {
    if (!this.apiBase) {
      throw new Error('API base not configured')
    }

    const normalizedModel = this.normalizeModel(model, this.apiBase)
    const requestBody = this.useResponsesAPI
      ? this.buildResponsesRequestBody(normalizedModel, messages[messages.length-1], tools, options) // Responses style
      : this.buildRequestBody(normalizedModel, messages, tools, options) // Chat Completions style

    const url = this.useResponsesAPI
      ? `${this.apiBase}/responses`
      : `${this.apiBase}/chat/completions`
    const headers: Record<string, string> = {
      'Content-Type': 'application/json'
    }

    if (this.apiKey) {
      headers['Authorization'] = `Bearer ${this.apiKey}`
    }

    try {
      const httpRequest = http.createHttp()
      const response = await httpRequest.request(url, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(requestBody),
        connectTimeout: 120000,
        readTimeout: 120000
      })

      httpRequest.destroy()

      if (response.responseCode !== 200) {
        throw new Error(`API request failed: ${response.responseCode}, ${response.result}`)
      }

      const responseBody = response.result as string
      return this.useResponsesAPI
        ? this.parseResponsesResponse(responseBody)
        : this.parseResponse(responseBody)
    } catch (error) {
      throw new Error(`Request failed: ${error}`)
    }
  }

  /**
   * 直接接收 OpenAIMessage[] 格式的聊天接口，不做 Message->OpenAIMessage 转换。
   * 调用方负责组装完整的 messages（含 system message）。
   * 不注入 systemPrompt，不处理 tools。
   * extraBody 支持 vLLM 特有参数（skip_special_tokens, greedy, top_k, repetition_penalty）。
   */
  async chatRaw(
    messages: OpenAIMessage[],
    model: string,
    options: Record<string, string | number>,
    extraBody?: Record<string, string | number | boolean>
  ): Promise<LLMResponse> {
    if (!this.apiBase) {
      throw new Error('API base not configured')
    }

    const normalizedModel = this.normalizeModel(model, this.apiBase)
    const requestBody = this.buildRawRequestBody(normalizedModel, messages, options, extraBody)

    const url = `${this.apiBase}/chat/completions`
    const headers: Record<string, string> = {
      'Content-Type': 'application/json'
    }

    if (this.apiKey) {
      headers['Authorization'] = `Bearer ${this.apiKey}`
    }

    try {
      const httpRequest = http.createHttp()
      const response = await httpRequest.request(url, {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: JSON.stringify(requestBody),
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

  private buildRawRequestBody(
    model: string,
    messages: OpenAIMessage[],
    options: Record<string, string | number>,
    extraBody?: Record<string, string | number | boolean>
  ): RequestBody {
    const requestBody = new RequestBody()
    requestBody.model = model
    requestBody.messages = messages

    const thinkingConfig = new ThinkingConfig()
    thinkingConfig.type = this.enableThinking ? 'enabled' : 'disabled'
    requestBody.thinking = thinkingConfig

    if (options['max_tokens'] !== undefined) {
      let fieldName = this.maxTokensField
      if (!fieldName) {
        const lowerModel = model.toLowerCase()
        if (lowerModel.includes('glm') || lowerModel.includes('o1') || lowerModel.includes('gpt-5')) {
          fieldName = 'max_completion_tokens'
        } else {
          fieldName = 'max_tokens'
        }
      }
      if (fieldName === 'max_completion_tokens') {
        requestBody.max_completion_tokens = options['max_tokens'] as number
      } else {
        requestBody.max_tokens = options['max_tokens'] as number
      }
    }

    if (options['temperature'] !== undefined) {
      requestBody.temperature = options['temperature'] as number
    }

    if (options['top_p'] !== undefined) {
      requestBody.top_p = options['top_p'] as number
    }

    if (options['presence_penalty'] !== undefined) {
      requestBody.presence_penalty = options['presence_penalty'] as number
    }

    // vLLM extra_body fields
    if (extraBody !== undefined) {
      if (extraBody['skip_special_tokens'] !== undefined) {
        requestBody.skip_special_tokens = extraBody['skip_special_tokens'] as boolean
      }
      if (extraBody['greedy'] !== undefined) {
        requestBody.greedy = extraBody['greedy'] as boolean
      }
      if (extraBody['top_k'] !== undefined) {
        requestBody.top_k = extraBody['top_k'] as number
      }
      if (extraBody['repetition_penalty'] !== undefined) {
        requestBody.repetition_penalty = extraBody['repetition_penalty'] as number
      }
    }

    return requestBody
  }

  private buildRequestBody(
    model: string,
    messages: Message[],
    tools: ToolDefinition[],
    options: Record<string, string | number>
  ): RequestBody {
    const requestBody = new RequestBody()
    requestBody.model = model
    let openAIMessages = this.stripSystemParts(messages)

    if (this.systemPrompt !== null) {
      const systemMsg = new OpenAIMessage()
      systemMsg.role = 'system'
      systemMsg.content = this.systemPrompt
      openAIMessages = [systemMsg].concat(openAIMessages)
    }

    requestBody.messages = openAIMessages

    // 添加thinking参数，格式与responses API一致
    const thinkingConfig = new ThinkingConfig()
    thinkingConfig.type = this.enableThinking ? 'enabled' : 'disabled'
    requestBody.thinking = thinkingConfig

    if (tools.length > 0) {
      requestBody.tools = tools
      requestBody.tool_choice = 'auto'
    }

    if (options['max_tokens'] !== undefined) {
      let fieldName = this.maxTokensField
      if (!fieldName) {
        const lowerModel = model.toLowerCase()
        if (lowerModel.includes('glm') || lowerModel.includes('o1') || lowerModel.includes('gpt-5')) {
          fieldName = 'max_completion_tokens'
        } else {
          fieldName = 'max_tokens'
        }
      }
      if (fieldName === 'max_completion_tokens') {
        requestBody.max_completion_tokens = options['max_tokens'] as number
      } else {
        requestBody.max_tokens = options['max_tokens'] as number
      }
    }

    if (options['temperature'] !== undefined) {
      const lowerModel = model.toLowerCase()
      if (lowerModel.includes('kimi') && lowerModel.includes('k2')) {
        requestBody.temperature = 1.0
      } else {
        requestBody.temperature = options['temperature'] as number
      }
    }

    if (options['prompt_cache_key'] !== undefined && !this.apiBase.includes('generativelanguage.googleapis.com')) {
      requestBody.prompt_cache_key = options['prompt_cache_key'] as string
    }

    return requestBody
  }

  private buildResponsesRequestBody(
    model: string,
    message: Message, // only use the latest user message, no need to pass chat history
    tools: ToolDefinition[],
    options: Record<string, string | number>
  ): RequestBody {
    const requestBody = new RequestBody()
    requestBody.model = model
    requestBody.temperature = options['temperature'] as number || 0.7
    requestBody.store = true

    const thinkingConfig = new ThinkingConfig()
    thinkingConfig.type = this.enableThinking ? 'enabled' : 'disabled'
    requestBody.thinking = thinkingConfig

    // const reasoningConfig = new ReasoningConfig()
    // reasoningConfig.effort = 'minimal'
    // requestBody.reasoning = reasoningConfig

    // 添加previous_response_id如果存在
    if (this.previousResponseId) {
      requestBody.previous_response_id = this.previousResponseId
    }

    // 构建input内容
    let inputContent: InputContent[] = []

    if (!this.previousResponseId) {
      // 首次对话，添加system提示
      const systemInput: InputContent = {
        role: 'system',
        content: this.systemPrompt !== null ? this.systemPrompt : '你是一个惜墨如金但回答准确的个人助手，我们的用户通过佩戴的智能眼镜拍摄画面并与你交流，请你准确而简洁地进行回答。请使用纯文本，不要使用markdown排版。'
      }
      inputContent.push(systemInput)
    }

    if (message.images && message.images.length > 0) {
      // 视觉问答模式
      const userContent: InputMediaContent[] = []

      // 添加图像内容
      for (const image of message.images) {
        const mediaContent: InputMediaContent = {
          type: 'input_image',
          image_url: `data:${image.mime};base64,${image.url}`
        }
        userContent.push(mediaContent)
      }

      // 添加文本内容
      if (message.content) {
        const textContent: InputMediaContent = {
          type: 'input_text',
          text: message.content
        }
        userContent.push(textContent)
      }

      const userInput: InputContent = {
        role: 'user',
        content: userContent
      }
      inputContent.push(userInput)
    } else {
      // 纯文本模式
      const userInput: InputContent = {
        role: 'user',
        content: message.content
      }
      inputContent.push(userInput)
    }

    requestBody.input = inputContent
    return requestBody
  }

  private stripSystemParts(messages: Message[]): OpenAIMessage[] {
    const result: OpenAIMessage[] = []
    for (let i = 0; i < messages.length; i++) {
      const msg = messages[i]
      const openAIMsg = new OpenAIMessage()
      openAIMsg.role = msg.role

      // 处理包含图像的消息
      if (msg.images && msg.images.length > 0) {
        const contentParts: ContentPart[] = []

        // 添加文本内容
        if (msg.content) {
          const textPart: ContentPart = new ContentPart()
          textPart.type = 'text'
          textPart.text = msg.content
          contentParts.push(textPart)
        }

        // 添加图像内容
        for (const image of msg.images) {
          const imagePart: ContentPart = new ContentPart()
          imagePart.type = 'image_url'
          const imageUrl: ImageUrl = new ImageUrl()
          imageUrl.url = `data:${image.mime};base64,${image.url}`
          imagePart.image_url = imageUrl
          contentParts.push(imagePart)
        }

        openAIMsg.content = contentParts
      } else {
        // 纯文本消息
        openAIMsg.content = msg.content
      }

      if (msg.toolCalls.length > 0) {
        openAIMsg.tool_calls = msg.toolCalls
      }
      if (msg.toolCallID) {
        openAIMsg.tool_call_id = msg.toolCallID
      }
      result.push(openAIMsg)
    }
    return result
  }

  private normalizeModel(model: string, apiBase: string): string {
    const idx = model.indexOf('/')
    if (idx === -1) {
      return model
    }

    if (apiBase.toLowerCase().includes('openrouter.ai')) {
      return model
    }

    const prefix = model.substring(0, idx).toLowerCase()
    const specialPrefixes: string[] = ['moonshot', 'nvidia', 'groq', 'ollama', 'deepseek', 'google', 'openrouter', 'zhipu', 'mistral']

    let isSpecial = false
    for (let i = 0; i < specialPrefixes.length; i++) {
      if (specialPrefixes[i] === prefix) {
        isSpecial = true
        break
      }
    }

    if (isSpecial) {
      return model.substring(idx + 1)
    }

    return model
  }

  private parseResponse(body: string): LLMResponse {
    const result = new LLMResponse()

    const choicesIndex = body.indexOf('"choices":[')
    if (choicesIndex === -1) {
      result.content = ''
      result.finishReason = 'stop'
      return result
    }

    const firstChoiceStart = body.indexOf('{', choicesIndex + 10)
    if (firstChoiceStart === -1) {
      result.content = ''
      result.finishReason = 'stop'
      return result
    }

    let braceCount = 1
    let firstChoiceEnd = firstChoiceStart + 1
    while (firstChoiceEnd < body.length && braceCount > 0) {
      const char = body.charAt(firstChoiceEnd)
      if (char === '{') {
        braceCount++
      } else if (char === '}') {
        braceCount--
      }
      firstChoiceEnd++
    }

    const firstChoice = body.substring(firstChoiceStart, firstChoiceEnd)

    result.content = this.extractContentFromMessage(firstChoice)
    result.finishReason = this.extractFinishReason(firstChoice)
    if (result.finishReason === '') {
      result.finishReason = 'stop'
    }
    result.reasoningContent = this.extractFromChoice(firstChoice, 'reasoning_content')
    result.reasoning = this.extractFromChoice(firstChoice, 'reasoning')

    return result
  }

  private extractContentFromMessage(choiceStr: string): string {
    const messageIndex = choiceStr.indexOf('"message":{')
    if (messageIndex === -1) {
      return ''
    }

    const messageStart = choiceStr.indexOf('{', messageIndex + 10)
    if (messageStart === -1) {
      return ''
    }

    let braceCount = 1
    let messageEnd = messageStart + 1
    while (messageEnd < choiceStr.length && braceCount > 0) {
      const char = choiceStr.charAt(messageEnd)
      if (char === '{') {
        braceCount++
      } else if (char === '}') {
        braceCount--
      }
      messageEnd++
    }

    const messageStr = choiceStr.substring(messageStart, messageEnd)
    return this.extractFromChoice(messageStr, 'content')
  }

  private extractFinishReason(choiceStr: string): string {
    return this.extractFromChoice(choiceStr, 'finish_reason')
  }

  private extractFromChoice(str: string, key: string): string {
    const searchKey = '"' + key + '":"'
    let startIndex = 0
    let foundIndex = -1

    while (true) {
      const idx = str.indexOf(searchKey, startIndex)
      if (idx === -1) {
        break
      }
      foundIndex = idx
      startIndex = idx + searchKey.length
    }

    if (foundIndex === -1) {
      return ''
    }

    const valueStart = foundIndex + searchKey.length
    let valueEnd = valueStart
    let inEscape = false
    while (valueEnd < str.length) {
      const char = str.charAt(valueEnd)
      if (char === '"' && !inEscape) {
        break
      }
      if (char === '\\' && !inEscape) {
        inEscape = true
      } else {
        inEscape = false
      }
      valueEnd++
    }

    if (valueEnd > valueStart) {
      const raw = str.substring(valueStart, valueEnd);
      try {
        return JSON.parse('"' + raw + '"') as string;
      } catch (e) {
        return raw;
      }
    }
    return ''
  }

  private parseResponsesResponse(body: string): LLMResponse {
    const result = new LLMResponse()

    try {
      const jsonResponse = JSON.parse(body) as JSONResponse

      // 更新previousResponseId
      if (jsonResponse.id) {
        this.previousResponseId = jsonResponse.id
      }

      // 解析output字段
      if (jsonResponse.output && Array.isArray(jsonResponse.output)) {
        // 查找assistant的消息
        for (const item of jsonResponse.output) {
          if (item.type === 'message') {
            // 类型断言为ResponseMessage
            const assistantMessage = item as ResponseMessage
            if (assistantMessage.content && Array.isArray(assistantMessage.content)) {
              // 提取文本内容
              for (const content of assistantMessage.content) {
                if (content.type === 'output_text' && content.text) {
                  result.content = content.text
                  break
                }
              }
            }
          } else if (item.type === 'reasoning') {
            // 类型断言为ResponseReasoning
            const reasoningContent = item as ResponseReasoning
            if (reasoningContent.summary && Array.isArray(reasoningContent.summary)) {
              // 提取思考内容
              for (const summary of reasoningContent.summary) {
                if (summary.type === 'summary_text' && summary.text) {
                  result.reasoning = summary.text
                  break
                }
              }
            }
          }
        }
      }

      result.finishReason = jsonResponse.status || 'stop'

      // 解析usage信息
      if (jsonResponse.usage) {
        const usage = new UsageInfo()
        usage.promptTokens = jsonResponse.usage.input_tokens || 0
        usage.completionTokens = jsonResponse.usage.output_tokens || 0
        usage.totalTokens = jsonResponse.usage.total_tokens || 0
        result.usage = usage
      }

    } catch (error) {
      console.error('Error parsing responses API response:', error)
      result.content = ''
      result.finishReason = 'error'
    }

    return result
  }
}