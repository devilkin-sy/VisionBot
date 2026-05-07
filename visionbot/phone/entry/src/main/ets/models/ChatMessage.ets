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

  constructor(role: MessageRole, content: string, images: ImageContent[] = []) {
    this.id = Date.now().toString() + Math.random().toString(36).substr(2, 9)
    this.role = role
    this.content = content
    this.images = images
    this.timestamp = Date.now()
    this.isLoading = false
  }
}
