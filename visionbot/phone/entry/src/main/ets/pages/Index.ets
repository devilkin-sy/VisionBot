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

interface RetrieveResult {
  answer: boolean
  info: string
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
      this.buildInputArea()
    }
    .width('100%')
    .height('100%')
    // .backgroundColor('#F5F5F5')
  }

  @Builder
  buildHeader() {
    Row() {
      Column() {
        Text('后台服务')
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

      Column() {
        Text('OH Claw')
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
      
      Button('设置')
        .fontSize(14)
        .onClick(() => {
          router.push({ url: 'pages/Settings' })
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor('#FFFFFF')
    .expandSafeArea([SafeAreaType.KEYBOARD])
  }



  @Builder
  buildMessageList() {
    List({ scroller: this.scroller }) {
      ForEach(this.messages, (msg: ChatMessage) => {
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

  @Builder
  buildMessageItem(msg: ChatMessage) {
    Row() {
      if (msg.role === MessageRole.USER) {
        Blank()
      }

      Column() {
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
              .fontSize(16)
              .fontColor(msg.role === MessageRole.USER ? '#FFFFFF' : '#000000')
          }
        }
      }
      .padding(12)
      .borderRadius(12)
      .backgroundColor(msg.role === MessageRole.USER ? '#ff06c316' : '#59dadada')
      .constraintSize({ maxWidth: '80%' })

      if (msg.role === MessageRole.ASSISTANT) {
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
            const reply = await this.sendMessage()
            const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, reply)
            assistantMessage.isLoading = false
            this.messages.pop()
            this.messages.push(assistantMessage)
          })

        Button('发送')
          .height(48)
          .margin({ left: 8 })
          .enabled(!this.isLoading && (this.inputText.trim().length > 0 || this.selectedImages.length > 0))
          .onClick(async() => { // 和上面的onSubmit是一样的
            const reply = await this.sendMessage()
            const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, reply)
            assistantMessage.isLoading = false
            this.messages.pop()
            this.messages.push(assistantMessage)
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

  private async sendMessage(): Promise<string> {
    return this.sendMessageWithProvider(this.provider!)
  }

  private async sendMessageWithProvider(provider: OpenAICompatProvider): Promise<string> {
    // 检查是否有文字或图像可以发送
    if ((!this.inputText.trim() && this.selectedImages.length === 0) || this.isLoading) {
      return ''
    }

    this.isLoading = true
    try {
      return await this.executeSendMessageWithProvider(provider)
    } finally {
      this.isLoading = false
      this.scrollToBottom()
    }
  }

  // 核心发送消息逻辑（不处理 isLoading 状态）
  private async executeSendMessageWithProvider(provider: OpenAICompatProvider): Promise<string> {
    // 创建包含文字和图像的用户消息
    const userMessage = new ChatMessage(
      MessageRole.USER,
      this.inputText.trim(),
      [...this.selectedImages]
    )
    this.messages.push(userMessage)

    const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, '')
    assistantMessage.isLoading = true
    this.messages.push(assistantMessage)

    // 清空输入和选中的图像
    this.inputText = ''
    this.selectedImages = []

    this.scrollToBottom()

    try {
      const protocolMessages: ProtocolMessage[] = []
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

      const chatOptions: Record<string, string | number> = {}
      chatOptions['temperature'] = 0.7

      const response = await provider.chat(
        protocolMessages,
        [],
        this.model,
        chatOptions
      )

      return response.content || '抱歉，我没有收到回复。'
    } catch (error) {
      return `发生错误: ${error}`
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
          "\n" +
          "必须遵循的规则：\n" +
          "1. 注意回答格式,一定不要漏掉<answer>等符号。\n" +
          "2. “是否找到物体”项取值仅包含：yes/no。\n" +
          "3. “相关信息”包含简单的分析，如“【物品】在桌子上的蓝色笔记本电脑右边”。\n" +
          "4. 描述位置信息的时候，不要用“【物品】在图片的右下角位置”这种绝对位置信息，而是用其他物品作为参照物描述位置信息，例如“【物品】在桌子上的蓝色笔记本电脑右边。”\n"
      case 'aicoach_imgs':
        return '你是健身动作识别AI。你会收到同一个10秒时间窗口内按时间顺序排列的多张帧图（可视为短视频片段）。\n' +
          '请对整个窗口的健身活动进行整理与分析，并只返回JSON（不要任何额外文字）。\n' +
          'JSON格式：\n' +
          '{\n' +
          '  activity: 动作名称（深蹲/俯卧撑/拉伸/休息/无人/跑步/器械/其他）, \n' +
          '  phase: 动作阶段（standing/down/up/bottom/hold/unknown）, \n' +
          '  round: 本窗口内完成的轮数（整数，null if unknown）, \n' +
          '  moving: 是否在运动（boolean）, \n' +
          '  confidence: 置信度（0-1）, \n' +
          '  description: overall描述（1句话）\n' +
          '}'
      case 'aicoach_ques':
        return "你是一个专业健身教练。你将收到用户的健身数据记录，及用户的提问。请结合健身记录为用户提供解答。\n" +
          "请使用纯文本，不要使用markdown排版。回答要简洁明确。"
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
      provider.setUseResponsesAPI(this.useResponseAPI)
      provider.setEnableThinking(this.enableThinking)
      this.providersById[msgId] = provider
      console.info(`Created new provider for id: ${msgId} with task: ${msgTask}`)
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
    const isRetrieveTask = msgTask && msgTask.toLowerCase() === 'retrieve'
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
    const messageOutPath = `${outDir}/message_out.json`

    // 处理 aicoach_imgs 任务：分析健身图片，追加到记忆列表，写入message_out
    if (task.task && task.task.toLowerCase() === 'aicoach_imgs') {
      await this.executeAicoachImgsTask(task, messageOutPath)
      return
    }

    // 处理 aicoach_ques 任务：基于记忆回答用户问题，写入message_out
    if (task.task && task.task.toLowerCase() === 'aicoach_ques') {
      await this.executeAicoachQuesTask(task, messageOutPath)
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
      const reply = await this.executeSendMessageWithProvider(task.provider)
      this.inputText = '' // sengMessage()中没清理掉，手动处理
      this.selectedImages = []  // sengMessage()中没清理掉，手动处理
      console.info(`Q: ${task.content} | A: ${reply}`)

      // 检查是否为 retrieve task
      let displayReply: string = reply
      let taskComplete: boolean = false
      
      if (task.task && task.task.toLowerCase() === 'retrieve') {
        // 解析 retrieve 响应
        const retrieveResult = this.resolveAnswer_Retrieve(reply)
        displayReply = retrieveResult.info
        taskComplete = retrieveResult.answer
        // 更新任务完成状态
        this.completedTasksById[task.id] = taskComplete
        console.info(`Retrieve task - answer: ${retrieveResult.answer}, info: ${retrieveResult.info}, complete: ${taskComplete}`)
        
        // 如果任务完成，清理队列中同 id 的任务
        if (taskComplete) {
          const originalLength = this.taskQueue.length
          this.taskQueue = this.taskQueue.filter(item => item.id !== task.id)
          const removedCount = originalLength - this.taskQueue.length
          if (removedCount > 0) {
            console.info(`Removed ${removedCount} pending tasks for completed id: ${task.id}`)
          }
        }
      }

      // 将 info 加入聊天
      const assistantMessage = new ChatMessage(MessageRole.ASSISTANT, displayReply)
      assistantMessage.isLoading = false
      this.messages.pop()
      this.messages.push(assistantMessage)

      // 只有 answer 为 true 时才保存 message_out
      if (taskComplete) {
        const outputMessage: PollingMessageOut = {
          id: task.id,
          content: displayReply,
          timestamp: Date.now()
        }
        this.saveMessageOut(messageOutPath, outputMessage)
      }

    } catch (error) {
      console.error(`Failed to execute API call for task ${task.id}:`, error)
      
      // 发送错误响应
      const errorResponse: PollingMessageOut = {
        id: task.id,
        content: `发生错误: ${error}`,
        error: true,
        timestamp: Date.now()
      }

      // 保存到message_out.json
      this.saveMessageOut(messageOutPath, errorResponse)
    }
  }

    // 处理aicoach_imgs任务：分析健身图片，追加到记忆列表，写入message_out
  private async executeAicoachImgsTask(task: TaskQueueItem, messageOutPath: string): Promise<void> {
    try {
      console.info(`Executing aicoach_imgs task for id: ${task.id}`)

      const protocolMessages: ProtocolMessage[] = []
      const userMsg = new ProtocolMessage()
      userMsg.role = 'user'
      userMsg.content = task.content || '请分析当前健身动作'
      userMsg.images = task.images
      protocolMessages.push(userMsg)

      const chatOptions: Record<string, string | number> = {}
      chatOptions['temperature'] = 0.7
      const response = await task.provider.chat(protocolMessages, [], this.model, chatOptions)
      const analysis = response.content || ''

      // 追加到aicoach记忆列表
      this.aicoachMem.push(analysis)
      console.info(`aicoach_imgs analysis: ${analysis}`)

      // 写入message_out
      const output: PollingMessageOut = {
        id: task.id,
        content: analysis,
        timestamp: Date.now()
      }
      this.saveMessageOut(messageOutPath, output)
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

  // 处理aicoach_ques任务：基于记忆回答用户问题，写入message_out
  private async executeAicoachQuesTask(task: TaskQueueItem, messageOutPath: string): Promise<void> {
    try {
      console.info(`Executing aicoach_ques task for id: ${task.id}`)

      const context = this.buildAicoachContext()
      const question = task.content || '请总结之前的健身情况'
      const prompt = context.length > 0
        ? `以下是之前的健身分析记录：\n${context}\n\n用户问题：${question}`
        : `暂无健身分析记录\n用户问题：${question}`

      const protocolMessages: ProtocolMessage[] = []
      const userMsg = new ProtocolMessage()
      userMsg.role = 'user'
      userMsg.content = prompt
      userMsg.images = []
      protocolMessages.push(userMsg)

      const chatOptions: Record<string, string | number> = {}
      chatOptions['temperature'] = 0.7
      const response = await task.provider.chat(protocolMessages, [], this.model, chatOptions)
      const answer = response.content || ''

      console.info(`aicoach_ques answer: ${answer}`)

      // 写入message_out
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

  // 构建aicoach记忆上下文字符串
  private buildAicoachContext(): string {
    return this.aicoachMem.length > 0 ? this.aicoachMem.join('\n') : ''
  }

  private resolveAnswer_Retrieve(response: string): RetrieveResult {
    console.log('AI返回的完整响应:', response);

    const answerMatch = response.match(/<answer>(.*?)<\/answer>/s);
    const infoMatch = response.match(/<info>(.*?)<\/info>/s);

    const infoMatch_str = infoMatch ? infoMatch[1].trim() : ''
    if (!answerMatch || !(answerMatch[1].trim()==='yes' || answerMatch[1].trim()==='no')) {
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
