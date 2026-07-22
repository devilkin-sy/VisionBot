export class UsageInfo {
  promptTokens: number = 0
  completionTokens: number = 0
  totalTokens: number = 0
}

export class CacheControl {
  type: string = ''
}

export class ContentBlock {
  type: string = ''
  text: string = ''
  cacheControl?: CacheControl
}

export class FunctionCall {
  name: string = ''
  arguments: string = ''
  thoughtSignature: string = ''
}

export class GoogleExtra {
  thoughtSignature: string = ''
}

export class ExtraContent {
  google?: GoogleExtra
}

export class ToolCall {
  id: string = ''
  type: string = ''
  function?: FunctionCall
  name: string = ''
  arguments: Record<string, string> = {}
  thoughtSignature: string = ''
  extraContent?: ExtraContent
}

export class ReasoningDetail {
  format: string = ''
  index: number = 0
  type: string = ''
  text: string = ''
}

export class LLMResponse {
  content: string = ''
  reasoningContent: string = ''
  toolCalls: ToolCall[] = []
  finishReason: string = ''
  usage?: UsageInfo
  reasoning: string = ''
  reasoningDetails: ReasoningDetail[] = []
}

export class Message {
  role: string = ''
  content: string = ''
  reasoningContent: string = ''
  systemParts: ContentBlock[] = []
  toolCalls: ToolCall[] = []
  toolCallID: string = ''
  images: ImageContent[] = []
}

export class ToolFunctionDefinition {
  name: string = ''
  description: string = ''
  parameters: Record<string, string> = {}
}

export class ToolDefinition {
  type: string = ''
  function: ToolFunctionDefinition = new ToolFunctionDefinition()
}

export class ThinkingConfig {
  type: string = 'enabled' // enabled, disabled, auto
}

export class ReasoningConfig {
  effort: string = 'minimal' // minimal, low, medium, high
}

export interface InputContent {
  role: string
  content: string | InputMediaContent[]
}

export interface InputMediaContent {
  type: string
  image_url?: string
  text?: string
}

export class RequestBody {
  model?: string = ''
  // messages?: OpenAIMessage[] = [] // For Chat API 这么写即使打问号也一定会被初始化带上！
  messages?: OpenAIMessage[] // For Chat API
  input?: InputContent[] // For responses API
  tools?: ToolDefinition[]
  tool_choice?: string
  max_tokens?: number
  max_completion_tokens?: number
  temperature?: number
  top_p?: number
  presence_penalty?: number
  // vLLM extra_body fields (merged into top-level JSON by OpenAI client)
  skip_special_tokens?: boolean
  greedy?: boolean
  top_k?: number
  repetition_penalty?: number
  prompt_cache_key?: string
  previous_response_id?: string
  store?: boolean
  thinking?: ThinkingConfig
  reasoning?: ReasoningConfig
}

export interface ImageContent {
  url: string
  mime: string
}

export class ImageUrl {
  url: string = ''
}

export class ContentPart {
  type: string = ''
  text?: string
  image_url?: ImageUrl
}

export class OpenAIMessage {
  role: string = ''
  content: string | ContentPart[] = ''
  tool_calls?: ToolCall[]
  tool_call_id?: string
}

export class APIResponseMessage {
  content: string = ''
  reasoning_content: string = ''
  reasoning: string = ''
  reasoning_details: ReasoningDetail[] = []
}

export class APIResponseChoice {
  message: APIResponseMessage = new APIResponseMessage()
  finish_reason: string = ''
}

export class ResponseOutputContent {
  type: string = ''
  text?: string
}

export class ResponseMessage {
  type: string = 'message'
  role: string = ''
  content: ResponseOutputContent[] = []
  status: string = ''
  id: string = ''
}

export class ResponseReasoning { // GLM-4.7会返回推理内容
  type: string = 'reasoning'
  summary: ResponseOutputContent[] = []
  status: string = ''
  id: string = ''
}

export class APIResponse {
  choices: APIResponseChoice[] = []
}

export interface APIUsage {
  input_tokens?: number
  output_tokens?: number
  total_tokens?: number
}

export interface JSONResponse {
  id?: string
  object?: string
  model?: string
  created_at?: number
  output?: (ResponseMessage | ResponseReasoning)[]
  status?: string
  previous_response_id?: string
  thinking?: ThinkingConfig
  reasoning?: ReasoningConfig
  usage?: APIUsage
}

export interface ResponseItem {
  type: string
  role?: string
  content?: ResponseOutputContent[]
  status?: string
  id?: string
  summary?: ResponseOutputContent[]
}

export class ResponsesAPIResponse {
  id: string = ''
  object: string = ''
  model: string = ''
  created_at: number = 0
  output: (ResponseMessage | ResponseReasoning)[] = []
  status: string = ''
  previous_response_id?: string
  thinking: ThinkingConfig = new ThinkingConfig()
  reasoning?: ReasoningConfig
  usage: UsageInfo = new UsageInfo()
}
