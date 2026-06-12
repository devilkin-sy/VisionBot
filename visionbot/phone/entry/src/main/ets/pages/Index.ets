import common from '@ohos.app.ability.common'
import { ChatMessage, MessageRole, ImageContent } from '../models/ChatMessage'
import picker from '@ohos.file.picker'
import fs from '@ohos.file.fs'
import { fileIo, ListFileOptions } from '@kit.CoreFileKit';
import util from '@ohos.util'
import router from '@ohos.router'
import { Message as ProtocolMessage } from '../models/ProtocolTypes'
import { OpenAICompatProvider } from '../providers/OpenAICompatProvider'
import { TimerManager } from '../entryability/EntryAbility'

// 定义设置项数据模型
interface SettingsEntry {
  id: string
  name: string
  apiKey: string
  apiBase: string
  model: string
  useResponseAPI: boolean
  enableThinking: boolean
  isDefault: boolean
}

// 定义轮询消息接口
interface PollingMessageImage {
  path: string
  mime?: string
}

interface PollingMessageIn {
  id: string
  content?: string
  images?: PollingMessageImage[]
  timestamp: number
  task?: string
}

interface PollingMessageOut {
  id: string
  content: string
  error?: boolean
  timestamp: number
}

interface FileInfo {
  filePath: string
  fileName: string
  num: number
}

interface ResolveResult { // 对API返回做模板化解析
  answer: boolean
  info: string
}

interface SendResult {
  content: string
  loadingMsgIndex: number
}

// 任务队列项
interface TaskQueueItem {
  id: string
  task?: string
  provider: OpenAICompatProvider
  content?: string
  images: ImageContent[]
  timestamp: number
}

@Entry
@Component
struct Index {
  @State messages: ChatMessage[] = []
  @State inputText: string = ''
  @State isLoading: boolean = false
  @State apiKey: string = ''
  @State apiBase: string = 'https://ark.cn-beijing.volces.com/api/v3'
  @State model: string = 'Doubao-Seed-2.0-Code'
  @State selectedImages: ImageContent[] = []
  @State useResponseAPI: boolean = true // API类型选择：true为responses API，false为chat API
  @State enableThinking: boolean = true // thinking开关
  @State currentConfigName: string = '' // 当前配置名称

  private provider?: OpenAICompatProvider
  private scroller: Scroller = new Scroller()

  private base64 = new util.Base64Helper();
  private context = getContext(this) as common.UIAbilityContext;
  private processed_msg_in: string[] = []; // message_in已处理列表
  private providersById: Record<string, OpenAICompatProvider> = {}; // 按id管理provider字典
  private completedTasksById: Record<string, boolean> = {}; // 按id管理任务完成状态字典
  private taskQueue: TaskQueueItem[] = []; // 任务队列
  private aicoachMem: string[] = []; // aicoach记忆列表，持续记录运动反馈
  private aicardMem: string[] = []; // aicard记忆列表，持续记录牌局分析
  private proactiveProvider?: OpenAICompatProvider // 主动服务专用provider
  private proactiveMem: string[] = [] // 全局记忆，根据记忆进行主动服务、建议
  private lastProactiveTime: number = 0 // 上次主动介入时间戳
  private readonly PROACTIVE_MEM_MAX = 7

  private addToProactiveMem(record: string): void {
    this.proactiveMem.push(record)
    if (this.proactiveMem.length > this.PROACTIVE_MEM_MAX) {
      this.proactiveMem = this.proactiveMem.slice(-this.PROACTIVE_MEM_MAX)
    }
  }

  @State enableBackgroundPolling: boolean = true // 后台轮询开关，默认开启
  private pollingCallback: () => void = async () => {
    // if (!this.isLoading) {await this.checkMessageIn()}
    await this.checkMessageIn()
  }

  aboutToAppear() {
    // 清空历史信息
    this.clearFolder(`${this.context.filesDir}/in`)
    this.clearFolder(`${this.context.filesDir}/assets`)

    this.messages.push(new ChatMessage(MessageRole.ASSISTANT, '你好！我是你的AI助手。请先在设置中配置你的API密钥，然后就可以开始聊天了。'))
    // 注册轮询回调
    if (this.enableBackgroundPolling) {
      TimerManager.getInstance().registerCallback(this.pollingCallback)
    }
  }

  aboutToDisappear() {
    // 取消注册轮询回调
    if (this.enableBackgroundPolling) {
      TimerManager.getInstance().unregisterCallback(this.pollingCallback)
    }
  }

  onPageShow(): void {
    this.loadSettings()
  }



  // 从本地存储加载设置
  // 创建默认设置项
  private createDefaultEntry(): SettingsEntry {
    return {
      id: Date.now().toString(),
      name: '默认配置',
      apiKey: '',
      apiBase: 'https://ark.cn-beijing.volces.com/api/v3',
      model: 'Doubao-Seed-2.0-Code',
      useResponseAPI: true,
      enableThinking: true,
      isDefault: true
    }
  }

  // 获取配置文件路径
  private getSettingsFilePath(): string {
    // 直接使用固定路径，避免globalThis问题
    // return '/data/storage/el2/base/haps/entry/settings.json'
    return `${this.context.filesDir}/settings.json`
  }

  // 从应用沙箱加载设置
  private loadSettings(): void {
    try {
      const filePath = this.getSettingsFilePath()
      console.log('Loading settings from:', filePath)
      
      let settingsEntries: SettingsEntry[] = []
      
      try {
        // 检查文件是否存在
        fs.accessSync(filePath)
        
        // 使用readText方法直接读取文本文件
        const entriesJson = fs.readTextSync(filePath)
        settingsEntries = JSON.parse(entriesJson)
      } catch (readError) {
        // 文件不存在或读取失败，创建默认配置
        console.log('Settings file not found or read error, creating default')
        const defaultEntry = this.createDefaultEntry()
        settingsEntries = [defaultEntry]
        
        // 保存默认配置
        const content = JSON.stringify(settingsEntries)
        
        // 先检查文件是否存在，如果存在则删除
        try {
          fs.accessSync(filePath)
          fs.unlinkSync(filePath)
        } catch (e) {
          // 文件不存在，直接创建
        }
        
        // 创建新文件并写入内容
        let file = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE)
        fs.writeSync(file.fd, content)
        fs.closeSync(file)
      }
      
      // 确保有默认项
      if (settingsEntries.length > 0 && !settingsEntries.some(e => e.isDefault)) {
        settingsEntries[0].isDefault = true
        // 保存更新
        const content = JSON.stringify(settingsEntries)
        
        // 先检查文件是否存在，如果存在则删除
        try {
          fs.accessSync(filePath)
          fs.unlinkSync(filePath)
        } catch (e) {
          // 文件不存在，直接创建
        }
        
        // 创建新文件并写入内容
        let file = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE)
        fs.writeSync(file.fd, content)
        fs.closeSync(file)
      }
      
      const defaultEntry = settingsEntries.find(e => e.isDefault) || settingsEntries[0]
      
      if (defaultEntry) {
        this.apiKey = defaultEntry.apiKey
        this.apiBase = defaultEntry.apiBase
        this.model = defaultEntry.model
        this.useResponseAPI = defaultEntry.useResponseAPI
        this.enableThinking = defaultEntry.enableThinking
        this.currentConfigName = defaultEntry.name
      }
      this.initProvider()
    } catch (error) {
      console.error('Failed to load settings:', error)
      // 加载失败时使用默认配置
      const defaultEntry = this.createDefaultEntry()
      this.apiKey = defaultEntry.apiKey
      this.apiBase = defaultEntry.apiBase
      this.model = defaultEntry.model
      this.useResponseAPI = defaultEntry.useResponseAPI
      this.enableThinking = defaultEntry.enableThinking
      this.currentConfigName = defaultEntry.name
      this.initProvider()
    }
  }

  build() {
    Column() {
      this.buildHeader()
      this.buildMessageList()
      if (!this.enableBackgroundPolling) {
        this.buildInputArea() // this.enableBackgroundPolling开启，即后台服务模式下，不显示聊天组件
      }
    }
    .width('100%')
    .height('100%')
    // .backgroundColor('#F5F5F5')
  }

  @Builder
  buildHeader() {
    Row() {
      Column() {
        Text(!this.enableBackgroundPolling ? '前台模式' : '后台模式')
          .fontColor('#182431')
          .fontSize(10)
          .fontWeight(FontWeight.Bold)

        Toggle({
          type: ToggleType.Switch,
          isOn: this.enableBackgroundPolling
        })
          .selectedColor('#ff3dbf00')
          .onChange((isOn: boolean) => {
            this.enableBackgroundPolling = isOn
            if (this.enableBackgroundPolling) {
              TimerManager.getInstance().registerCallback(this.pollingCallback)
            } else {
              TimerManager.getInstance().unregisterCallback(this.pollingCallback)
            }
          })
      } .margin(4)

      if (!this.enableBackgroundPolling) {
        Column() {
          Text('OH Chatbot')  // 前台聊天模式title
            .fontSize(20)
            .fontWeight(FontWeight.Bold)

          // 显示当前配置名称，使用小点、浅色样式
          if (this.currentConfigName) {
            Text('• ' + this.currentConfigName)
              .fontSize(12)
              .fontColor('#999999')
              .margin({ top: 2 })
          }
        }
        .layoutWeight(1)
      } else {
        Column() {
          Text('VisionBot Service')  // 后台服务模式title
            .fontSize(25)
            .fontWeight(FontWeight.Bold)
        }
        .layoutWeight(1)
      }

      if (!this.enableBackgroundPolling) {
        Button('设置')
          .fontSize(14)
          .onClick(() => {
            router.push({ url: 'pages/Settings' })
          })
      } else {
        Blank()
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor('#FFFFFF')
    .expandSafeArea([SafeAreaType.KEYBOARD])
  }



  private getDisplayMessages(): ChatMessage[] {
    if (!this.enableBackgroundPolling) {
      return this.messages
    }
    return this.messages.filter((msg: ChatMessage) => { // 后台模式仅显示后台任务相关消息
      if (msg.role === MessageRole.USER) {
        return false
      }
      if (msg.task === 'chat') {
        return false
      }
      return true
    })
  }

  @Builder
  buildMessageList() {
    List({ scroller: this.scroller }) {
      ForEach(this.getDisplayMessages(), (msg: ChatMessage) => {
        ListItem() {
          this.buildMessageItem(msg)
        }
      }, (msg: ChatMessage) => msg.id)
    }
    .layoutWeight(1)
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .expandSafeArea([SafeAreaType.KEYBOARD])
  }

  private formatTimestamp(timestamp: number, needdate: boolean): string {
    const date = new Date(timestamp)
    const year = date.getFullYear()
    const month = (date.getMonth() + 1).toString().padStart(2, '0')
    const day = date.getDate().toString().padStart(2, '0')
    const hours = date.getHours().toString().padStart(2, '0')
    const minutes = date.getMinutes().toString().padStart(2, '0')
    const seconds = date.getSeconds().toString().padStart(2, '0')
    const milliseconds = date.getMilliseconds().toString().padStart(3, '0')
    if (needdate) {
      return `${year}-${month}-${day} ${hours}:${minutes}:${seconds}.${milliseconds}`
    } else {
      return `${hours}:${minutes}:${seconds}.${milliseconds}`
    }
  }

  @Builder
  buildMessageItem(msg: ChatMessage) {
    Row() {
      if (msg.role === MessageRole.USER && !this.enableBackgroundPolling) {
        Blank()
      }

      Column() {
        if (msg.role === MessageRole.ASSISTANT) {
          // 助手消息，在气泡左上角显示时间戳（后台服务状态下同时显示任务类型）
          Text((this.enableBackgroundPolling && msg.task && msg.task !== 'chat') ?
            `${this.formatTimestamp(msg.timestamp, true)} • ${msg.task}` :
            `${this.formatTimestamp(msg.timestamp, true)}`)
            .fontSize(!this.enableBackgroundPolling ? 10 : 16)
            .fontColor('#50000000')
            .margin({ bottom: 6 })
            .alignSelf(ItemAlign.Start)
        }

        if (msg.isLoading) {
          LoadingProgress()
            .width(24)
            .height(24)
            // .color('#ff66deff')
        } else {
          // 显示图像
          if (msg.images && msg.images.length > 0) {
            ForEach(msg.images, (image: ImageContent) => {
              Image(`data:${image.mime};base64,${image.url}`)
                .width(200)
                // .height(100)
                .objectFit(ImageFit.Cover)
                .borderRadius(8)
                .margin({ bottom: 8 })
            })
          }
          
          // 显示文字内容
          if (msg.content) {
            Text(msg.content)
              .fontSize(!this.enableBackgroundPolling ? 16 : 25)
              .fontColor(msg.role === MessageRole.USER ? '#FFFFFF' : '#000000')
              .alignSelf(msg.role === MessageRole.USER ? ItemAlign.End : ItemAlign.Start)
          }
        }
        if (msg.role === MessageRole.USER) {
          // 用户消息，右下角显示时间戳
          Text(this.formatTimestamp(msg.timestamp, false))
            .fontSize(!this.enableBackgroundPolling ? 10 : 16)
            .fontColor('#bbffffff')
            .margin({ top: 6 })
            .alignSelf(ItemAlign.End)
        }
      }
      .padding(12)
      .borderRadius(12)
      .backgroundColor(!this.enableBackgroundPolling ? (msg.role === MessageRole.USER ? '#ff06c316' : '#59dadada') : '#59dadada')
      .constraintSize({ maxWidth: !this.enableBackgroundPolling ? '80%' : '100%' })
      .width(!this.enableBackgroundPolling ? undefined : '100%')

      if (msg.role === MessageRole.ASSISTANT && !this.enableBackgroundPolling) {
        Blank()
      }
    }
    .width('100%')
    .margin({ top: 4, bottom: 4 })
  }

  @Builder
  buildInputArea() {
    Column() {
      // 待发送图像预览区
      if (this.selectedImages.length > 0) {
        Row() {
          ForEach(this.selectedImages, (image: ImageContent, index: number) => {
            Stack() {
              Image(`data:${image.mime};base64,${image.url}`)
                .width(60)
                .height(60)
                .objectFit(ImageFit.Cover)
                .borderRadius(8)
              Button('×', { type: ButtonType.Circle})
                .width(24)
                .height(24)
                .fontSize(16)
                .fontColor('#cb000000')
                .backgroundColor('#8bffffff')
                .borderRadius(12)
                // .margin({ top: -2, right: -2 })
                .onClick(() => {
                  this.selectedImages.splice(index, 1)
                })
            }
            .margin({ top: 8, left:2, right:2 })
            .layoutWeight(0)
          })
        }
        .padding({ left: 12, right: 12, bottom: 8 })
      }

      // 输入和发送区
      Row() {
        Button('+')
          .width(48)
          .height(48)
          .fontSize(24)
          .onClick(() => {
            this.selectImage()
          })

        TextInput({ text: this.inputText, placeholder: '输入消息...' })
          .layoutWeight(1)
          .height(48)
          .margin({ left: 8 })
          .onChange((value: string) => {
            this.inputText = value
          })
          .onSubmit(async() => {
            const result = await this.sendMessage()
            if (result.loadingMsgIndex < 0) {
              return
            }
            const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, result.content)
            assistantMessage.isLoading = false
            this.messages[result.loadingMsgIndex] = assistantMessage
          })

        Button('发送')
          .height(48)
          .margin({ left: 8 })
          .enabled(!this.isLoading && (this.inputText.trim().length > 0 || this.selectedImages.length > 0))
          .onClick(async() => { // 和上面的onSubmit是一样的
            const result = await this.sendMessage()
            if (result.loadingMsgIndex < 0) {
              return
            }
            const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, result.content)
            assistantMessage.isLoading = false
            this.messages[result.loadingMsgIndex] = assistantMessage
          })
      }
      .width('100%')
      .padding(12)
    }
    .backgroundColor('#FFFFFF')
  }

  private initProvider(): void {
    this.provider = new OpenAICompatProvider(this.apiKey, this.apiBase)
    this.provider.setUseResponsesAPI(this.useResponseAPI)
    this.provider.setEnableThinking(this.enableThinking)
  }

  private async selectImage(): Promise<void> {
    try {
      const photoPicker = new picker.PhotoViewPicker()
      const options: picker.PhotoSelectOptions = {
        MIMEType: picker.PhotoViewMIMETypes.IMAGE_TYPE, // 设置为仅允许图片类型
        maxSelectNumber: 5 // 设置最多选择5张
      };

      const result = await photoPicker.select(options); // 传入参数

      if (result && result.photoUris) {
        for (const uri of result.photoUris) {
          const imageContent = await this.readImageToBase64(uri)
          if (imageContent) {
            this.selectedImages.push(imageContent)
          }
        }
      }
    } catch (error) {
      console.error('Image selection error:', error)
    }
  }

  private async readImageToBase64(uri: string): Promise<ImageContent | null> {
    try {
      const file = await fs.open(uri, fs.OpenMode.READ_ONLY)
      const fileInfo = await fs.stat(uri)
      const buffer = new ArrayBuffer(fileInfo.size)
      await fs.read(file.fd, buffer)
      await fs.close(file.fd)
      
      // 获取MIME类型
      const ext = uri.split('.').pop()?.toLowerCase() || 'jpg'
      const mimeMap: Record<string, string> = {
        'jpg': 'image/jpeg',
        'jpeg': 'image/jpeg',
        'png': 'image/png',
        'gif': 'image/gif',
        'webp': 'image/webp',
        'bmp': 'image/bmp'
      }
      const mime = mimeMap[ext] || 'image/jpeg'
      
      // 转换为base64
      const base64: string = this.base64.encodeToStringSync(new Uint8Array(buffer))
      
      return {
        url: base64,
        mime: mime
      }
    } catch (error) {
      console.error('Image read error:', error)
      return null
    }
  }

  private async sendMessage(task?: string): Promise<SendResult> {
    return this.sendMessageWithProvider(this.provider!, task)
  }

  private async sendMessageWithProvider(provider: OpenAICompatProvider, task?: string): Promise<SendResult> {
    // 检查是否有文字或图像可以发送
    if ((!this.inputText.trim() && this.selectedImages.length === 0) || this.isLoading) {
      return { content: '', loadingMsgIndex: -1 }
    }

    this.isLoading = true
    try {
      return await this.executeSendMessageWithProvider(provider, false, task)
    } finally {
      this.isLoading = false
      this.scrollToBottom()
    }
  }

  // 核心发送消息逻辑（不处理 isLoading 状态）
  private async executeSendMessageWithProvider(provider: OpenAICompatProvider, noHistory: boolean = false, task?: string): Promise<SendResult> {
    // 创建包含文字和图像的用户消息
    const userMessage = new ChatMessage(
      MessageRole.USER,
      this.inputText.trim(),
      [...this.selectedImages],
      task || 'chat'
    )
    this.messages.push(userMessage)

    const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, '', [], task || 'chat')
    assistantMessage.isLoading = true
    this.messages.push(assistantMessage)
    const loadingMsgIndex = this.messages.length - 1

    // 清空输入和选中的图像
    this.inputText = ''
    this.selectedImages = []

    this.scrollToBottom()

    try {
      const protocolMessages: ProtocolMessage[] = []

      if (noHistory) { // 只带当前提问
        const pm = new ProtocolMessage()
        pm.role = 'user'
        pm.content = userMessage.content
        pm.images = userMessage.images
        protocolMessages.push(pm)
      } else { // 将this.messages所有历史信息放入
        for (let i = 0; i < this.messages.length; i++) {
          const m = this.messages[i]
          if (!m.isLoading) {
            const pm = new ProtocolMessage()
            pm.role = m.role === MessageRole.USER ? 'user' : 'assistant'
            pm.content = m.content
            pm.images = m.images
            protocolMessages.push(pm)
          }
        }
      }

      const chatOptions: Record<string, string | number> = {}
      chatOptions['temperature'] = 0.7

      const response = await provider.chat(
        protocolMessages,
        [],
        this.model,
        chatOptions
      )

      return { content: response.content || '抱歉，我没有收到回复。', loadingMsgIndex: loadingMsgIndex }
    } catch (error) {
      return { content: `发生错误: ${error}`, loadingMsgIndex: loadingMsgIndex }
    }
  }

  private scrollToBottom(): void {
    setTimeout(() => {
      this.scroller.scrollEdge(Edge.Bottom)
    }, 100)
  }

  hasFile(filePath: string): boolean {
    try {
      const stat = fs.statSync(filePath);
      return stat.isFile();
    } catch {
      return false;
    }
  }

  private clearFolder(folderPath: string) {
    try {
      // 1. 检查文件夹是否存在
      if (!fs.accessSync(folderPath)) {
        console.info(`Folder does not exist: ${folderPath}`);
        return;
      }

      // 2. 获取文件夹下的所有条目（文件和子文件夹名）
      const items: string[] = fs.listFileSync(folderPath);

      // 3. 遍历删除每个文件（假设只有文件，没有文件夹）
      for (const item of items) {
        const itemPath = `${folderPath}/${item}`;
        fs.unlinkSync(itemPath);
        console.info(`All files deleted from folder: ${folderPath}`);
      }
    } catch (err) {
      const error = err as BusinessError;
      console.error(`Failed to delete files: ${error.message}`);
    }
  }

  // 根据task类型获取system prompt
  private getSystemPromptForTask(task?: string): string {
    const defaultPrompt = '你是一个惜墨如金但回答准确的个人助手，我们的用户通过佩戴的智能眼镜拍摄画面并与你交流，请你准确而简洁地进行回答。请使用纯文本，不要使用markdown排版。'
    
    if (!task) {
      return defaultPrompt
    }
    
    switch (task.toLowerCase()) {
      case 'a':
        return '你是一个只用文言文回答的助手。'
      case 'b':
        return '你是一个在海外留学过的中国助手，回答问题喜欢中英夹杂。'
      case 'retrieve':
        // return "你是一个找物专家，擅长分析画面中的物体信息，当前用户佩戴摄像头寻找物体，请你协助定位物体。\n" +
        //   "接下来在你找到目标物体之前，将循环提供新的摄像头画面给你，请你分析画面中是否存在目标物体。\n" +
        return "你是一个找物品的能手，能够根据输入的图片找到用户需要的物品。\n" +
          "当你第一次收到用户输入时，你需要根据文本信息获取用户需要的【物品】是什么，然后在输入的图像中去寻找这个信息。如果找到了【物品】，则描述出其位置；否则，你将记住这个【物品】，并在下一次输入的图像中继续去寻找物品，直到在某一次的输入图像中找到这个【物品】。\n" +
          "你每一次的回复要尽量简洁。首先，你要回答这次的输入中是否找到【物品】。如果找到了物品，回答【已找到】，并根据图片中的【其他物品】描述该【物品】的相对位置；否则回答【未找到】。\n" +
          "在接下来的每一个操作回合，你必须严格按照要求输出以下格式：\n" +
          "<answer>{是否找到物体}</answer>\n" +
          "<info>{相关信息}</info>\n" +
          "<valid>{是否为“寻找某物体”的明确任务}</valid>\n" +
          "\n" +
          "必须遵循的规则：\n" +
          "1. 注意回答格式,一定不要漏掉<answer>等符号。\n" +
          "2. “answer”项取值仅包含：yes/no。\n" +
          "3. “info”项包含简单的分析，如“【物品】在桌子上的蓝色笔记本电脑右边”。\n" +
          "4. “valid”项取值仅包含：yes/no。\n" +
          "5. 只要曾经具备查找目标，valid即为yes。\n" +
          "6. 描述位置信息的时候，不要用“【物品】在图片的右下角位置”这种绝对位置信息，而是用其他物品作为参照物描述位置信息，例如“【物品】在桌子上的蓝色笔记本电脑右边。”\n"
      case 'aicoach_imgs':
        return '你是健身动作识别AI。你会收到同一个5秒时间窗口内按时间顺序排列的多张帧图（可视为短视频片段）。\n' +
          '请对整个窗口的健身活动进行整理与分析，并只返回JSON（不要任何额外文字）。\n' +
          'JSON格式：\n' +
          '{\n' +
          '  activity: 动作名称（深蹲/俯卧撑/拉伸/休息/无人/跑步/器械/其他）, \n' +
          '  phase: 动作阶段（standing/down/up/bottom/hold/unknown）, \n' +
          '  round: 本窗口内完成的轮数（整数，null if unknown）, \n' +
          '  moving: 是否在运动（boolean）, \n' +
          '  confidence: 置信度（0-1）, \n' +
          '  description: overall描述（1句话）,\n' +
          '  posture_quality: 体态质量（良好/一般/需要注意/unknown）,\n' +
          '  body_type: 体型大致估计（偏瘦/适中/偏壮/unknown）,\n' +
          '  environment: 运动环境（室内健身房/室内居家/户外公园/户外街道/other）,\n' +
          '  intensity: 运动强度估计（低/中/高/unknown）,\n' +
          '  age_estimate: 年龄大致估计（青少年/青年/中年/老年/unknown）,\n' +
          '  posture_notes: 体态相关注意事项（1-2句话，无则留空）,\n' +
          '  effort_level: 用户努力程度（轻松/适中/吃力/unknown）\n' +
          '}'
      case 'aicoach_ques':
        return "你是一个专业健身教练。你将收到用户的健身数据记录（包括新增的posture_quality/body_type/environment/intensity/age_estimate/posture_notes/effort_level等字段），及用户的提问。请结合健身记录为用户提供解答。\n" +
          "回答时注意：\n" +
          "1. 充分利用体态、环境、强度等信息给出个性化建议\n" +
          "2. 可以根据历史记录推荐适合的运动计划\n" +
          "3. 对于计数不太确定的情况，不要过于强调精确数字\n" +
          "4. 保持鼓励、正面的语调\n" +
          "建议文本要求：简短、口语化、适合语音播报，1-2句话，不要使用markdown或特殊符号。"
      case 'aicard_imgs': // KEY：记牌
        return '你是掼蛋记牌AI。你会收到同一个时间窗口内按时间顺序排列的多张帧图（可视为短视频片段）。\n' +
          '请识别并记录窗口内发生的所有关键牌局事件，用于后续记牌与策略分析。只返回JSON（不要任何额外文字）。\n' +
          'JSON格式：\n' +
          '{\n' +
          '  phase: 牌局阶段（发牌/出牌中/进贡还贡/结算/等待/unknown）, \n' +
          '  round: 当前轮次（整数，从1开始，null if unknown）, \n' +
          '  events: [\n' +
          '    {\n' +
          '      player: 玩家位置（上家/下家/对家/自己/unknown）, \n' +
          '      action: 行为（出牌/过牌/进贡/还贡/抗贡/接风/报牌/其他）, \n' +
          '      cards: 具体牌面（如：33344、10JQKA、大王小王，无则填null）, \n' +
          '      hand_type: 牌型（单张/对子/三张/三带二/顺子/同花顺/炸弹/天王炸/其他/null）\n' +
          '    }\n' +
          '  ], \n' +
          '  moving: 牌局是否在进行中（boolean）, \n' +
          '  confidence: 整体置信度（0-1）, \n' +
          '  description: 本窗口整体描述（1句话，如：上家出三带二，对家过牌，自己接风出顺子）\n' +
          '}'
      case 'aicard_ques':
        return "你是一个专业掼蛋教练。你将收到用户的牌局记录（含各玩家出牌历史、剩余牌估算等），及用户的提问。\n" +
          "请基于记牌信息为用户提供精准的出牌建议、牌型分析或局势判断。\n" +
          "请使用**纯文本**，不要使用markdown排版，不要使用特殊标记（你的文本会被系统朗读）。**请保持回答准确、简短，直击要点**。"
      case 'aicoach_proactive':
        return "你是一个主动健身服务AI。你会持续收到用户的健身全局记忆，每条记录格式为：[ISO时间戳] [TAG] 内容。\n" +
          "TAG类型说明：\n" +
          "- [RECORDS]：健身动作分析结果（JSON格式，含activity/phase/round/confidence，以及posture_quality/body_type/environment/intensity/age_estimate/posture_notes/effort_level等新增字段）\n" +
          "- [QUES]：用户提问与AI回答记录（Q: 用户问题 | A: AI回答）\n" +
          "- [PROACTIVE]：你主动给出的建议记录\n" +
          "你的任务是：基于全局记忆判断当前是否需要主动向用户提供建议，如果需要则生成建议内容。\n" +
          "在接下来的每一个操作回合，你必须严格按照要求输出以下格式：\n" +
          "<answer>{是否需要介入}</answer>\n" +
          "<info>{相关信息}</info>\n" +
          "\n" +
          "介入判断与建议策略：\n" +
          "1. 注意回答格式,一定不要漏掉<answer>等符号。\n" +
          "2. “answer”项取值仅包含：yes/no。\n" +
          "3. “info”项如果介入，给出简短的建议文本（1-2句话，纯文本，适合语音播报）；如果不介入，填空字符串。\n" +
          "4. 体态方面：posture_quality为'需要注意'时，根据posture_notes内容提醒用户注意姿势。\n" +
          "5. 努力程度方面：effort_level为'吃力'时，建议适当休息；为'轻松'时，可建议适当增加强度。\n" +
          "6. 运动项目切换：activity变化时，给出提示，例如现在正在做什么运动，并给出改运动的简单动作建议。\n" +
          "7. 运动状态转换：用户从运动状态（moving=true）转为休息状态（activity=休息）时，可总结这段运动的表现。\n" +
          "8. 运动持续性：注意观察用户运动的连贯性，鼓励坚持。\n" +
          "9. 环境适应：根据environment字段给出适当建议（如户外注意防晒，健身房注意安全等）。\n" +
          "10. **避免频繁介入**：参考[PROACTIVE]或[QUES]服务记录的时间戳，如果距离上次服务不足15秒，则不介入。\n" +
          "11. 识别置信度低（confidence < 0.6）时，不要基于不确定的数据分析，改为给出鼓励性建议。\n" +
          "12. 运动计划：根据用户的运动模式，可适时建议今天的运动目标或下一步动作。\n" +
          "13. 有效建议：避免重复的建议内容。\n" +
          "建议文本要求：简短、口语化、适合语音播报，1-2句话，不要使用markdown或特殊符号，保持积极鼓励的语调。"
      default:
        return defaultPrompt
    }
  }

  // 检查message_in.json文件
  private async checkMessageIn(): Promise<void> {
    try {
      const inDir = `${this.context.filesDir}/in`
      const outDir = `${this.context.filesDir}/out`

      // 确保 in 目录存在
      if (!fileIo.accessSync(inDir)) {
        fileIo.mkdirSync(inDir)
        console.info('Created in directory')
      }

      // 确保 out 目录存在
      if (!fileIo.accessSync(outDir)) {
        fileIo.mkdirSync(outDir)
        console.info('Created out directory')
      }

      // 列出 in 目录下的所有文件
      let listFileOption: ListFileOptions = {
        recursion: false,
        listNum: 0,
        filter: {
          suffix: ['.json'],
          displayName: ['message_in_*.json'],
          fileSizeOver: 0,
          lastModifiedAfter: new Date(0).getTime()
        }
      };
      let files = fileIo.listFileSync(inDir, listFileOption);

      // 从文件名中提取数字并排序
      const fileInfoList: FileInfo[] = files.map((filePath: string): FileInfo => {
        const fileName = filePath.split('/').pop() || filePath.split('\\').pop() || filePath
        const match = fileName.match(/message_in_(\d+)\.json/)
        const num = match ? parseInt(match[1], 10) : -1
        return { filePath, fileName, num } as FileInfo
      }).filter((item: FileInfo) => item.num !== -1)
        .sort((a: FileInfo, b: FileInfo) => a.num - b.num)

      // 找出未处理的文件
      const unprocessedFiles: FileInfo[] = fileInfoList.filter((item: FileInfo) => !this.processed_msg_in.includes(item.fileName))

      if (unprocessedFiles.length > 0) {
        // 处理最早的一个未处理文件
        const fileToProcess = unprocessedFiles[0]
        this.processed_msg_in.push(fileToProcess.fileName)

        console.info(`Processing file: ${fileToProcess.fileName}`)

        // 读取文件内容
        const messageInContent = fs.readTextSync(`${inDir}/${fileToProcess.filePath}`)
        const messageInData: PollingMessageIn[] = JSON.parse(messageInContent)
        
        // 检查是否是有效的消息格式
        if (messageInData && Array.isArray(messageInData)) {
          // 处理每条消息并加入任务队列
          for (const messageItem of messageInData) {
            await this.enqueueMessageTask(messageItem)
          }
        } else {
          console.error('Invalid message_in.json format: expected array')
        }

        // TODO 删除处理后的文件逻辑待完善
        // fs.unlinkSync(`${inDir}/${fileToProcess.filePath}`)
      }

      // 完成任务编排后，尝试触发API调用（异步）
      this.tryProcessTaskQueue()

    } catch (error) {
      console.error('Error checking message in files:', error)
    }
  }

  // 将消息任务加入队列
  private async enqueueMessageTask(messageItem: PollingMessageIn): Promise<void> {
    // 检查消息是否包含必要字段
    if (!messageItem.id || (!messageItem.content && !messageItem.images)) {
      console.error('Invalid message item: missing id or content/images')
      return
    }
    
    // 提取id和task
    const msgId = messageItem.id
    const msgTask = messageItem.task
    
    console.info(`Enqueuing message - id: ${msgId}, task: ${msgTask}`)
    
    // 检查是否为 retrieve 任务且已完成
    if (msgTask && msgTask.toLowerCase() === 'retrieve' && this.completedTasksById[msgId]) {
      console.info(`Retrieve task for id ${msgId} already completed, skipping...(enqueueMessageTask stage)`)
      return
    } else {
      console.info(`new Retrieve task: id - ${msgId}, completed - ${this.completedTasksById[msgId]}`)
    }

    const isRetrieveTask = msgTask && msgTask.toLowerCase() === 'retrieve'
    const isAicoachImgsTask = msgTask && msgTask.toLowerCase() === 'aicoach_imgs'
    const isAicoachQuesTask = msgTask && msgTask.toLowerCase() === 'aicoach_ques'
    const isAicardImgsTask = msgTask && msgTask.toLowerCase() === 'aicard_imgs'
    const isAicardQuesTask = msgTask && msgTask.toLowerCase() === 'aicard_ques'

    // 获取或创建对应的provider
    let provider: OpenAICompatProvider
    if (this.providersById[msgId]) {
      // 已存在该id，复用provider
      provider = this.providersById[msgId]
      console.info(`Reusing existing provider for id: ${msgId}`)
    } else {
      // 新id，创建新provider
      const systemPrompt = this.getSystemPromptForTask(msgTask)
      provider = new OpenAICompatProvider(this.apiKey, this.apiBase, systemPrompt)

      if (isRetrieveTask) {
        provider.setUseResponsesAPI(true) // retrieve使用response API
      } else if (isAicoachImgsTask || isAicoachQuesTask || isAicardImgsTask || isAicardQuesTask) {
        provider.setUseResponsesAPI(false) // aicoach使用chat API，由this.aicoachMem管理记忆
      } else {
        provider.setUseResponsesAPI(this.useResponseAPI)
      }

      provider.setEnableThinking(this.enableThinking)
      this.providersById[msgId] = provider
      console.info(`Created new provider for id: ${msgId} with task: ${msgTask}, useResponsesAPI: ${isRetrieveTask}`)
    }
    
    // 处理图片（如果有）
    let processedImages: ImageContent[] = []
    if (messageItem.images && Array.isArray(messageItem.images)) {
      for (const imageItem of messageItem.images) {
        if (!imageItem.path) {
          console.error('Invalid image item: missing path')
          continue
        }
        
        // 读取图片文件并转换为base64
        const imagePath = `${this.context.filesDir}/assets/${imageItem.path}`
        try {
          fs.accessSync(imagePath)
          const imageContent = await this.readImageToBase64(imagePath)
          if (imageContent) {
            processedImages.push(imageContent)
          }
        } catch (error) {
          console.error(`Failed to read image file ${imagePath}:`, error)
        }
      }
    }

    // 检查是否是retrieve任务且队列中已有同id的任务
    const existingTaskIndex = this.taskQueue.findIndex(item => item.id === msgId)

    if (isRetrieveTask && existingTaskIndex !== -1) {
      // 追加图片到现有任务
      const existingTask = this.taskQueue[existingTaskIndex]
      existingTask.images.push(...processedImages)
      // if (messageItem.content) {
      //   existingTask.content = messageItem.content
      // }
      console.info(`Appended images to existing retrieve task for id: ${msgId}`)
    } else {
      // 创建新任务加入队列
      const newTask: TaskQueueItem = {
        id: msgId,
        task: msgTask,
        provider: provider,
        content: messageItem.content,
        images: processedImages,
        timestamp: messageItem.timestamp || Date.now()
      }
      this.taskQueue.push(newTask)
      console.info(`Added new task to queue for id: ${msgId}, queue length: ${this.taskQueue.length}`)
    }
  }

  // 尝试处理任务队列
  private tryProcessTaskQueue(): void {
    if (this.isLoading || this.taskQueue.length === 0) {
      return
    }
    // 异步调用API处理任务
    this.processNextTaskFromQueue()
  }

  // 从队列中取出下一个任务并处理
  private async processNextTaskFromQueue(): Promise<void> {
    if (this.isLoading || this.taskQueue.length === 0) {
      return
    }

    this.isLoading = true
    const task = this.taskQueue.shift() // 取出队首任务

    if (!task) {
      this.isLoading = false
      return
    }

    try {
      if (task.task && task.task.toLowerCase() === 'retrieve' && this.completedTasksById[task.id]) {
        console.info(`Retrieve task for id ${task.id} already completed, skipping...(executeApiCallForTask stage)`)
      } else {
        await this.executeApiCallForTask(task)
      }
    } catch (error) {
      console.error(`Failed to process task ${task.id}:`, error)
    } finally {
      this.isLoading = false
      this.scrollToBottom()
      // 处理完一个任务后，继续处理下一个
      // this.tryProcessTaskQueue()
    }
  }

  // 执行API调用
  private async executeApiCallForTask(task: TaskQueueItem): Promise<void> {
    const outDir = `${this.context.filesDir}/out`

    if (task.task && task.task.toLowerCase() === 'aicoach_imgs') {
      this.executeAicoachImgsTask(task, `${outDir}/message_out_aicoach_imgs.json`)
      return
    }

    if (task.task && task.task.toLowerCase() === 'aicoach_ques') {
      this.executeAicoachQuesTask(task, `${outDir}/message_out_aicoach_ques.json`)
      return
    }

    if (task.task && task.task.toLowerCase() === 'aicard_imgs') {
      this.executeAicardImgsTask(task, `${outDir}/message_out_aicard_imgs.json`)
      return
    }

    if (task.task && task.task.toLowerCase() === 'aicard_ques') {
      this.executeAicardQuesTask(task, `${outDir}/message_out_aicard_ques.json`)
      return
    }

    if (task.task && task.task.toLowerCase() === 'retrieve') {
      await this.executeRetrieveTask(task, `${outDir}/message_out_retrieve.json`) // sync!!
      return
    }

    try {
      console.info(`Executing API call for task id: ${task.id}`)

      // 准备发送消息
      if (task.content) {
        this.inputText = task.content
      }
      this.selectedImages = [...task.images]

      // 使用指定的provider发送消息
      const result = await this.executeSendMessageWithProvider(task.provider, false, task.task)
      this.inputText = '' // sengMessage()中没清理掉，手动处理
      this.selectedImages = []  // sengMessage()中没清理掉，手动处理
      console.info(`Q: ${task.content} | A: ${result.content}`)

      const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, result.content, [], task.task || 'chat')
      assistantMessage.isLoading = false
      this.messages[result.loadingMsgIndex] = assistantMessage

    } catch (error) {
      console.error(`Failed to execute API call for task ${task.id}:`, error)
    }
  }

  // 处理aicoach_imgs任务：分析健身图片，追加到记忆列表，写入message_out，并触发主动服务检测
  private async executeAicoachImgsTask(task: TaskQueueItem, messageOutPath: string): Promise<void> {
    try {
      console.info(`Executing aicoach_imgs task for id: ${task.id}`)

      this.inputText = task.content || '请分析当前健身动作'
      this.selectedImages = [...task.images]

      const result = await this.executeSendMessageWithProvider(task.provider, true, task.task)
      this.inputText = ''
      this.selectedImages = []
      const analysis = result.content

      this.aicoachMem.push(analysis)
      console.info(`aicoach_imgs analysis: ${analysis}`)

      const assistantMsg = new ChatMessage(MessageRole.ASSISTANT, analysis, [], task.task || 'aicoach_imgs')
      assistantMsg.isLoading = false
      this.messages[result.loadingMsgIndex] = assistantMsg

      const output: PollingMessageOut = {
        id: task.id,
        content: analysis,
        timestamp: Date.now()
      }
      this.saveMessageOut(messageOutPath, output)

      this.triggerProactiveService(analysis, task.id)
    } catch (error) {
      console.error('aicoach_imgs error:', error)
      this.saveMessageOut(messageOutPath, {
        id: task.id,
        content: `分析失败: ${error}`,
        error: true,
        timestamp: Date.now()
      })
    }
  }

  // 处理aicoach_ques任务：基于记忆回答用户问题，写入message_out，问答记录同时计入主动服务的全局记忆proactiveMem
  private async executeAicoachQuesTask(task: TaskQueueItem, messageOutPath: string): Promise<void> {
    try {
      console.info(`Executing aicoach_ques task for id: ${task.id}`)

      const context = this.buildAicoachContext()
      const question = task.content || '请总结之前的健身情况'
      const prompt = context.length > 0
        ? `以下是之前的健身分析记录：\n${context}\n\n用户问题：${question}`
        : `暂无健身分析记录\n用户问题：${question}`

      this.inputText = prompt
      this.selectedImages = [...task.images]

      const result = await this.executeSendMessageWithProvider(task.provider, true, task.task)
      this.inputText = ''
      this.selectedImages = []
      const answer = result.content

      console.info(`aicoach_ques answer: ${answer}`)

      const timestamp = new Date().toISOString();
      this.addToProactiveMem(`[${timestamp}] [QUES] Q: ${question} | A: ${answer}`);

      const assistantMsg = new ChatMessage(MessageRole.ASSISTANT, answer, [], task.task || 'aicoach_ques')
      assistantMsg.isLoading = false
      this.messages[result.loadingMsgIndex] = assistantMsg

      const output: PollingMessageOut = {
        id: task.id,
        content: answer,
        timestamp: Date.now()
      }
      this.saveMessageOut(messageOutPath, output)
    } catch (error) {
      console.error('aicoach_ques error:', error)
      this.saveMessageOut(messageOutPath, {
        id: task.id,
        content: `回答失败: ${error}`,
        error: true,
        timestamp: Date.now()
      })
    }
  }

  private async executeAicardImgsTask(task: TaskQueueItem, messageOutPath: string): Promise<void> {
    try {
      console.info(`Executing aicard_imgs task for id: ${task.id}`)

      this.inputText = task.content || '请分析当前牌局'
      this.selectedImages = [...task.images]

      const result = await this.executeSendMessageWithProvider(task.provider, true, task.task)
      this.inputText = ''
      this.selectedImages = []
      const analysis = result.content

      this.aicardMem.push(analysis)
      console.info(`aicard_imgs analysis: ${analysis}`)

      const assistantMsg = new ChatMessage(MessageRole.ASSISTANT, analysis, [], task.task || 'aicard_imgs')
      assistantMsg.isLoading = false
      this.messages[result.loadingMsgIndex] = assistantMsg

      const output: PollingMessageOut = {
        id: task.id,
        content: analysis,
        timestamp: Date.now()
      }
      this.saveMessageOut(messageOutPath, output)
    } catch (error) {
      console.error('aicard_imgs error:', error)
      this.saveMessageOut(messageOutPath, {
        id: task.id,
        content: `分析失败: ${error}`,
        error: true,
        timestamp: Date.now()
      })
    }
  }

  private async executeAicardQuesTask(task: TaskQueueItem, messageOutPath: string): Promise<void> {
    try {
      console.info(`Executing aicard_ques task for id: ${task.id}`)

      const context = this.buildAicardContext()
      const question = task.content || '请分析当前牌局形势'
      const prompt = context.length > 0
        ? `以下是之前的牌局分析记录：\n${context}\n\n用户问题：${question}`
        : `暂无牌局分析记录\n用户问题：${question}`

      this.inputText = prompt
      this.selectedImages = [...task.images]

      const result = await this.executeSendMessageWithProvider(task.provider, true, task.task)
      this.inputText = ''
      this.selectedImages = []
      const answer = result.content

      console.info(`aicard_ques answer: ${answer}`)

      const assistantMsg = new ChatMessage(MessageRole.ASSISTANT, answer, [], task.task || 'aicard_ques')
      assistantMsg.isLoading = false
      this.messages[result.loadingMsgIndex] = assistantMsg

      const output: PollingMessageOut = {
        id: task.id,
        content: answer,
        timestamp: Date.now()
      }
      this.saveMessageOut(messageOutPath, output)
    } catch (error) {
      console.error('aicard_ques error:', error)
      this.saveMessageOut(messageOutPath, {
        id: task.id,
        content: `回答失败: ${error}`,
        error: true,
        timestamp: Date.now()
      })
    }
  }

  // 处理retrieve任务：发送消息，解析<answer>/<info>，写入message_out
  private async executeRetrieveTask(task: TaskQueueItem, messageOutPath: string): Promise<void> {
    try {
      console.info(`Executing retrieve task for id: ${task.id}`)

      if (task.content) {
        this.inputText = task.content
      }
      this.selectedImages = [...task.images]

      const result = await this.executeSendMessageWithProvider(task.provider, true, task.task) // in response mode, noHistory set to true
      this.inputText = ''
      this.selectedImages = []
      console.info(`Retrieve Q: ${task.content} | A: ${result.content}`)

      const res = this.resolveAnswer(result.content, 'retrieve')
      const displayReply = res.info
      const taskComplete = res.answer
      this.completedTasksById[task.id] = taskComplete
      console.info(`Retrieve task - Q: ${task.content}, answer: ${res.answer}, info: ${res.info}, complete: ${taskComplete}`)

      if (taskComplete) {
        const originalLength = this.taskQueue.length
        this.taskQueue = this.taskQueue.filter(item => item.id !== task.id)
        const removedCount = originalLength - this.taskQueue.length
        if (removedCount > 0) {
          console.info(`Removed ${removedCount} pending tasks for completed id: ${task.id}`)
        }
      }

      const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, displayReply, [], task.task || 'retrieve')
      assistantMessage.isLoading = false
      this.messages[result.loadingMsgIndex] = assistantMessage

      if (taskComplete) {
        const outputMessage: PollingMessageOut = {
          id: task.id,
          content: displayReply,
          timestamp: Date.now()
        }
        this.saveMessageOut(messageOutPath, outputMessage)
      }

    } catch (error) {
      console.error(`Failed to execute retrieve task ${task.id}:`, error)

      const errorResponse: PollingMessageOut = {
        id: task.id,
        content: `检索失败: ${error}`,
        error: true,
        timestamp: Date.now()
      }
      this.saveMessageOut(messageOutPath, errorResponse)
    }
  }

  private async triggerProactiveService(analysis: string, taskId: string): Promise<void> {
    const timestamp = new Date().toISOString();
    this.addToProactiveMem(`[${timestamp}] [RECORDS] ${analysis}`);
    await this.executeProactiveService(taskId);
  }

  private async executeProactiveService(taskId: string): Promise<void> {
    if (!this.proactiveProvider) {
      const prompt = this.getSystemPromptForTask('aicoach_proactive');
      this.proactiveProvider = new OpenAICompatProvider(this.apiKey, this.apiBase, prompt);
      this.proactiveProvider.setUseResponsesAPI(false);
      this.proactiveProvider.setEnableThinking(false);
    }
    const context = this.proactiveMem.join('\n'); // chat API需要手动拼接所有历史信息
    // const context = this.proactiveMem[this.proactiveMem.length-1] // response API自带记忆，只放最后一条记录
    // TODO proactiveMem还有来自aicoach_ques和aicoach_proactive本身的不定期新增内容，只取最后一条记录可能遗漏新内容
    const analysisPrompt = `记录：\n${context}\n请判断是否需要主动介入并给出建议。`;
    this.inputText = analysisPrompt;
    this.selectedImages = [];
    let intervene = false
    let message = ''
    try {
      const result = await this.executeSendMessageWithProvider(this.proactiveProvider, true, 'aicoach_proactive');
      this.inputText = '';
      this.selectedImages = [];
      try {
        const res = this.resolveAnswer(result.content, 'aicoach_proactive')
        message = res.info
        intervene = res.answer
        console.info(`Proactive task - : intervene: ${intervene}, msg: ${message}`);
      } catch (e) {
        console.error('Failed to parse proactive response:', e);
      }
      if (intervene && message) {
        const outDir = `${this.context.filesDir}/out`;
        const output: PollingMessageOut = {
          id: taskId,
          content: message,
          timestamp: Date.now()
        };
        this.saveMessageOut(`${outDir}/message_out_aicoach_proactive.json`, output);
        const timestamp = new Date().toISOString();
        this.addToProactiveMem(`[${timestamp}] [PROACTIVE] ${message}`);
        const assistantMsg = new ChatMessage(MessageRole.ASSISTANT, message, [], 'aicoach_proactive');
        assistantMsg.isLoading = false;
        this.messages[result.loadingMsgIndex] = assistantMsg;
      } else {
        const assistantMsg = new ChatMessage(MessageRole.ASSISTANT, 'proactive canceled', [], 'chat'); // 放个占位气泡，这里不能直接删除气泡，不然后面的气泡的index都变了
        assistantMsg.isLoading = false;
        this.messages[result.loadingMsgIndex] = assistantMsg;
      }
    } catch (error) {
      console.error('executeProactiveService error:', error);
    }
  }

  // 构建aicoach记忆上下文字符串
  private buildAicoachContext(): string {
    return this.aicoachMem.length > 0 ? this.aicoachMem.join('\n') : ''
  }

  private buildAicardContext(): string {
    return this.aicardMem.length > 0 ? this.aicardMem.join('\n') : ''
  }

  private resolveAnswer(response: string, task: string): ResolveResult {
    console.log('AI返回的完整响应:', response);

    const answerMatch = response.match(/<answer>(.*?)<\/answer>/s);
    const infoMatch = response.match(/<info>(.*?)<\/info>/s);
    const validMatch = response.match(/<valid>(.*?)<\/valid>/s);

    const infoMatch_str = infoMatch ? infoMatch[1].trim() : ''

    const has_answer = answerMatch && (answerMatch[1].trim()==='yes' || answerMatch[1].trim()==='no')
    const has_valid = validMatch && (validMatch[1].trim()==='yes' || validMatch[1].trim()==='no')
    switch (task.toLowerCase()) {
      case 'retrieve':
        {if (!has_answer || !has_valid) {
          console.error('无法解析AI响应:', response);
          return {
            answer: false,
            info: infoMatch_str
          }
        } else {
          return {
            answer: answerMatch[1].trim()==='yes' || validMatch[1].trim()==='no',
            info: infoMatch_str
          }
        }}
      case 'aicoach_proactive':
        {if (!has_answer) {
          console.error('无法解析AI响应:', response);
          return {
            answer: false,
            info: infoMatch_str
          }
        } else {
          return {
            answer: answerMatch[1].trim()==='yes',
            info: infoMatch_str
          }
        }}
      default:
        console.error(`未知的task类型: ${task}`);
        return {
          answer: false,
          info: infoMatch_str
        }
    }
  }


  // 保存消息到message_out.json
  private saveMessageOut(filePath: string, message: PollingMessageOut): void {
    try {
      // 读取或创建message_out.json
      let messageOutData: PollingMessageOut[] = []
      // 先不存历史
      // if (this.hasFile(filePath)) {
      //   const messageOutContent = fs.readTextSync(filePath)
      //   messageOutData = JSON.parse(messageOutContent)
      // } // 文件存在则加载历史数据

      // 添加新的输出消息
      messageOutData.push(message)

      // 保存message_out.json
      const outputContent = JSON.stringify(messageOutData)
      if (this.hasFile(filePath)) {
        fs.unlinkSync(filePath) // 写入之前先删除之前的文件
      }
      let outFile = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE)
      fs.writeSync(outFile.fd, outputContent)
      fs.closeSync(outFile)
    } catch (error) {
      console.error('Failed to save message_out.json:', error)
    }
  }
}
