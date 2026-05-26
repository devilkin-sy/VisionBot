export enum MessageRole {
  USER = 'user',
  ASSISTANT = 'assistant',
  SYSTEM = 'system'
}

export interface ImageContent {
  url: string
  mime: string
}

export class ChatMessage {
  id: string
  role: MessageRole
  content: string
  images: ImageContent[]
  timestamp: number
  isLoading: boolean
  task: string  // 用于在后台模式下，区分消息气泡对应的任务类型

  constructor(role: MessageRole, content: string, images: ImageContent[] = [], task: string = 'chat') {
    this.id = Date.now().toString() + Math.random().toString(36).substr(2, 9)
    this.role = role
    this.content = content
    this.images = images
    this.timestamp = Date.now()
    this.isLoading = false
    this.task = task
  }
}
