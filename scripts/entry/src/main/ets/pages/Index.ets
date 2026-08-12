import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import common from '@ohos.app.ability.common';
import hilog from '@ohos.hilog';
import camera from '@ohos.multimedia.camera';
import { util } from '@kit.ArkTS'
import { Markdown, MarkdownController } from '@luvi/lv-markdown-in'


import { AudioDeviceManager } from '../tools/audioDeviceManager'
import { TTSManager } from '../tools/ttsManager'
import { cameraServiceManager } from '../tools/cameraManager'
import { audioService } from '../tools/audioService'
import MultiCameraPage from './MultiCameraPage'
import ModelManager from './ModelManager'
import { OpenAICompatProvider } from '../tools/OpenAICompatProvider'
import { SystemChunk } from '../tools/systemChunk'
import {
  MAIN_MAX_TOKENS, MAIN_TEMPERATURE, MAIN_TOP_P, MAIN_TOP_K,
  MAIN_REPETITION_PENALTY, MAIN_PRESENCE_PENALTY
} from '../tools/visionbotConstants'
import { DelegationManager, DelegationHandoff } from '../tools/delegationManager'
import { AgentProvider } from '../tools/agentProvider'
import { LlamaEngine, DEFAULT_PREDICT_LENGTH, TokenStream } from '../engine/LlamaEngine'
import { LlamaState } from '../engine/LlamaState'

import { tag } from '@kit.ConnectivityKit';

const TAG: string = 'MainPage';
const DOMAIN: number = 0xFF00;

interface ChatMessage {
  role: 'user' | 'assistant';
  content: string;
  timestamp: number;
  delegation: string;
  delegationDone: boolean
}

@Entry
@Component
struct Index{
  @State message: string = 'VisionBot';
  @State replyMsg: string = '';
  @State permissionGranted: boolean = false;
  @State taskStatus: string = 'none'
  @State @Watch('onCameraChanged') selectedCamera: number = 0
  @State CameraServiceManager: cameraServiceManager = new cameraServiceManager(
    {
      getInTask: () => this.inTask,
      getTaskStatus: () => this.taskStatus,
      setInTask: (taskStatus: boolean) => { this.inTask = taskStatus },
      setMsg: (msg: string) => { this.message = msg }
    }
  )
  @State AudioService: audioService = new audioService({
    onSpeechDetected: TTSManager.stopImmediately
  })
  @State chatMessages: ChatMessage[] = [];
  @State useLocalModel: boolean = false
  @State localModelReady: boolean = false
  @State localModelStatus: string = '未加载'

  private chatScroller: Scroller = new Scroller();
  private modelManagerController: CustomDialogController = new CustomDialogController({
    builder: ModelManager(),
    autoCancel: true,
    customStyle: true
  })

  private context = getContext(this) as common.UIAbilityContext;
  private transmitting: boolean = true
  private serviceLoopId: number | null = null;
  private startTime: number = Date.now()
  private myController: XComponentController = new XComponentController();
  private inTask: boolean = false
  private multiCameraPageController: CustomDialogController = new CustomDialogController({
    builder: MultiCameraPage({ selectedCamera: $selectedCamera }),
    autoCancel: false,
    customStyle: true
  })
  @Provide cameraManager: camera.CameraManager | null = null;
  private dataCenter: SystemChunk | null = null
  private delegationMgr: DelegationManager | null = null
  private llamaEngine: LlamaEngine | null = null
  private localQueryText: string = ''
  private lastSentQuery: string = ''
  private engineListener: (s: LlamaState) => void = (s: LlamaState) => {
    this.localModelStatus = s.name
    this.localModelReady = s.name === 'ModelReady'
  }
  private onCameraChanged() {
    hilog.info(DOMAIN, TAG, `当前选择摄像头：${this.selectedCamera}`)
    this.CameraServiceManager.cameraPreview(this.selectedCamera)
  }
  private vlProvider: OpenAICompatProvider = new OpenAICompatProvider(
    'EMPTY',
    'https://u740374-90fc-3ce04d45.westb.seetacloud.com:8443/v1'
  )
  private vlModel: string = 'JoyAI-VL-Interaction-Preview'

  private count: number = 0
  // markdown渲染工具
  private markdownController: MarkdownController = new MarkdownController()

  // 函数定义
  async aboutToAppear() {
    await this.initPermissions()
    this.cameraManager = await this.CameraServiceManager.initCamera()
    TTSManager.initTtsEngine()
    this.AudioService.initAudioService()
    this.markdownController
      .setTextSize(14)
      .setTextLineHeight(16)
      .setTitleSize([26, 24, 22, 20, 18, 16])
      .setTitleLineHeight([26, 24, 22, 20, 18, 16])

    // Initialize the local LLM engine and register a state listener so
    // the UI can react when the model becomes ready.
    this.llamaEngine = LlamaEngine.getInstance(this.context)
    this.llamaEngine.addListener(this.engineListener)
  }

  async aboutToDisappear() {
  TTSManager.stopImmediately()
  await this.CameraServiceManager.releaseCamera();
  TTSManager.clearTTS()
  this.AudioService.releaseAudioService()
  if (this.llamaEngine) {
    this.llamaEngine.removeListener(this.engineListener)
  }
}

  async onPageShow() {
    this.CameraServiceManager.cameraPreview()
    if (this.taskStatus === 'vision') {
      this.CameraServiceManager.videoStream(1000)
      this.AudioService.startRecording()
    }
    this.transmitting = true
  }

  async onPageHide() {
    TTSManager.stopImmediately()
    this.transmitting = false
    await this.CameraServiceManager.releaseCamera()
    this.AudioService.stopRecording()
  }

  async initPermissions() {
    // 申请权限
    let permissionList: Array<Permissions> = [
      'ohos.permission.READ_MEDIA',
      'ohos.permission.WRITE_MEDIA',
      'ohos.permission.MICROPHONE',
      'ohos.permission.CAMERA',
      'ohos.permission.DISTRIBUTED_DATASYNC',
      'ohos.permission.INTERNET'
    ];
    let atManager = abilityAccessCtrl.createAtManager();
    await atManager.requestPermissionsFromUser(this.context, permissionList).then((data) => {
      this.permissionGranted = true;
    });
  }

  private startVisionBotService() {
    this.dataCenter = new SystemChunk(
      new OpenAICompatProvider(
        'EMPTY',
        'https://uu740374-90fc-3ce04d45.westb.seetacloud.com:8443/v1'        // 或其他在线大模型 API
      ),
      'Qwen3-VL-4B-Instruct',                             // summaryModel：中期摘要用
      'Qwen3-VL-4B-Instruct'                              // longTermModel：长期压缩用
    )
    this.delegationMgr =  new DelegationManager(
      new AgentProvider(
          'VxCgNvLTE.ChBUT3B1c21FbDRON0NGWmczEP27-eoHGAEqEJOZkHQ6EERhpZ2MKZYTigk.Er9iROU2gTfhRdBcUCE4QS-ESAkpo8j6dsfZ2d9OfMv_vL4ZOwD_6owoKib-KNJ6sk8Q1lFtEy5Ueh2XqnecmAeZ',
          '7668513391576745518'
        ),
      'backend-model'
    )
    this.startTime = Date.now()
    this.localQueryText = ''
    this.lastSentQuery = ''
    this.CameraServiceManager.videoStream(1000)
    this.setServiceLoop(1000)
    this.AudioService.startRecording()
  }

  private stopVisionBotService() {
    this.AudioService.stopRecording()
    this.CameraServiceManager.clearVideoStream()
    this.clearServiceLoop()
    this.localQueryText = ''
    this.lastSentQuery = ''
  }

  private setServiceLoop(loopTime: number = 1000) {
    if (!this.dataCenter) {
      hilog.error(DOMAIN, TAG, 'dataCenter未初始化')
      return
    }

    // 先清掉旧循环
    if (this.serviceLoopId !== -1) {
      clearTimeout(this.serviceLoopId)
      this.serviceLoopId = -1
    }

    const loop = async () => {
      if (this.serviceLoopId === -1) return

      // ★ 记录本次循环开始时间
      const loopStart = Date.now()
      // hilog.info(DOMAIN, TAG, `循环开始: ${new Date(loopStart).toISOString()}`)

      try {
        if (this.transmitting) {
          const curImgPack = this.CameraServiceManager.getCurrentImg()
          if (curImgPack.img.url === '') {
            hilog.warn(DOMAIN, TAG, '未读取到有效图片')
            return
          }
          const elapsedSec = (curImgPack.time - this.startTime) / 1000
          const timeFormat = `${elapsedSec.toFixed(1)} seconds`
          const curText = this.AudioService.getCurrentText()
          // hilog.info(DOMAIN, TAG, `获取输入文本: ${curText}`)
          if (curText != '') {
            this.appendChatMsg(curText, 'user', '', false)
            this.localQueryText = curText
          }
          this.dataCenter?.appendFrame(curImgPack.img, timeFormat, curText)

          await this.callMainModel(timeFormat, loopStart)
        }
      } catch (e) {
        hilog.error(DOMAIN, TAG, `循环异常: ${e}`)
      } finally {
        if (this.serviceLoopId === -1) return

        // ★ 计算本次循环实际耗时
        const elapsed = Date.now() - loopStart
        // 耗时不足 loopTime 则补齐等待，超过则立即开始下一次
        const waitMs = Math.max(0, loopTime - elapsed)
        this.serviceLoopId = setTimeout(loop, waitMs)
      }
    }

    this.serviceLoopId = setTimeout(loop, 0)
  }

  private clearServiceLoop() {
    this.count = 0
    if (this.serviceLoopId != -1) {
      this.AudioService.clearText()
      clearInterval(this.serviceLoopId)
      this.serviceLoopId = -1
    }
  }

  private async callMainModel(timeFormat: string, startTime: number) {
    // Branch to the local model path when the user has selected it.
    if (this.useLocalModel) {
      await this.callLocalModel(timeFormat, startTime)
      return
    }

    if (!this.dataCenter || !this.delegationMgr) {
      hilog.error(DOMAIN, TAG, '系统未初始化')
      return
    }
    if (!this.dataCenter.hasCurrentQuery()) {
      this.dataCenter.appendAssistantResponse('</silence>', timeFormat)
      return
    }
    // 计数
    if (this.count >= 250) { return } else { this.count += 1 }

    await this.dataCenter.prepareForInference()
    const handoffs = this.delegationMgr.prepareForInference()
    // 处理delegation内容
    for (const handoffRes of handoffs) {
      this.onDelegationComplete(handoffRes.taskId)
      this.appendChatMsg(handoffRes.summary, 'assistant', handoffRes.taskId, false)
      TTSManager.speakChunk(0, handoffRes.summary, Date.now().toString())
    }

    const messages = this.dataCenter.buildMessages()
    // hilog.info(DOMAIN, TAG, `获取模型输入成功: ${messages[messages.length-1].content}`)

    // 构建api输入
    const options: Record<string, string | number> = {
      'max_tokens': MAIN_MAX_TOKENS,
      'temperature': MAIN_TEMPERATURE,
      'top_p': MAIN_TOP_P,
      'presence_penalty': MAIN_PRESENCE_PENALTY
    }
    const extraBody: Record<string, string | number | boolean> = {
      'skip_special_tokens': false,
      'greedy': false,
      'top_k': MAIN_TOP_K,
      'repetition_penalty': MAIN_REPETITION_PENALTY
    }

    // request
    try {
      const preModel = Date.now()
      const response = await this.vlProvider.chatRaw(
        messages, this.vlModel, options, extraBody
      )
      const afterModel = Date.now()

      hilog.info(DOMAIN, TAG, `第${this.count}次对话循环, 获得模型回复：${response.content}`)

      // 9. 写回数据中心
      this.dataCenter.appendAssistantResponse(response.content, timeFormat)
      const taskId = this.delegationMgr.handleResponse(response.content)

      // 10. 提取播报文本 -> TTS
      const payload = this.extractPayload(response.content)
      const finalRes = Date.now()
      hilog.info(DOMAIN, TAG, `第${this.count}次对话循环, 预处理时间：${(preModel-startTime)/1000}s, 调用模型时间：${(afterModel-preModel)/1000}s, 后处理时间： ${(finalRes-afterModel)/1000}s`)
      if (payload !== null && payload.length > 0) {
        // 处理当前msg
        this.replyMsg = payload
        this.appendChatMsg(payload, 'assistant', taskId, taskId!='')
        TTSManager.speakChunk(1, payload, Date.now().toString())
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, `VL call failed: ${e}`)
      this.dataCenter.appendAssistantResponse('</silence>', timeFormat)
    }
  }

  /**
   * Local model inference path.
   *
   * Uses the on-device LlamaEngine instead of the remote OpenAICompatProvider.
   * The engine maintains its own conversation context (KV cache), so we only
   * need to prefill the current camera frame and send the user's text prompt.
   *
   * Unlike the remote path (which re-evaluates every loop because the remote
   * model sees fresh camera frames via SystemChunk's message building), the
   * local model is only called when a *new* query arrives. Repeated loops with
   * the same query are skipped to avoid feeding duplicate prompts into the
   * context.
   */
  private async callLocalModel(timeFormat: string, startTime: number) {
    if (!this.llamaEngine) {
      hilog.error(DOMAIN, TAG, '本地引擎未初始化')
      return
    }

    // Only call the local model when there's a new (unsent) query.
    if (!this.localQueryText || this.localQueryText === this.lastSentQuery) {
      return
    }

    // Require the model to be ready before calling.
    if (!this.localModelReady) {
      hilog.warn(DOMAIN, TAG, `本地模型未就绪 (state=${this.localModelStatus})`)
      return
    }

    const queryText = this.localQueryText
    this.lastSentQuery = queryText

    const preModel = Date.now()
    try {
      // 1. Prefill the current camera frame as an image for the VLM.
      // [临时测试] 跳过图像 prefill，仅测试纯文本响应速度
      // const curImgPack = this.CameraServiceManager.getCurrentImg()
      // if (curImgPack.img.url !== '') {
      //   const base64Helper = new util.Base64Helper()
      //   const uint8Array = base64Helper.decodeSync(curImgPack.img.url)
      //   const imageBuffer: ArrayBuffer = uint8Array.buffer.slice(
      //     uint8Array.byteOffset, uint8Array.byteOffset + uint8Array.byteLength
      //   )
      //   await this.llamaEngine.prefillImage(imageBuffer)
      //   hilog.info(DOMAIN, TAG, `本地模型：图像已 prefill (${imageBuffer.byteLength} bytes)`)
      // }

      // 2. Send the user prompt and collect the streaming response.
      const stream: TokenStream = this.llamaEngine.sendUserPrompt(queryText, DEFAULT_PREDICT_LENGTH)
      let response = ''
      while (true) {
        const chunk = await stream.next()
        if (chunk.done) break
        response += chunk.value
      }

      const afterModel = Date.now()
      hilog.info(DOMAIN, TAG,
        `本地模型回复 (耗时 ${(afterModel - preModel) / 1000}s): ${response}`)

      // 3. Display the response in the chat (same display path as remote).
      if (response.length > 0) {
        this.replyMsg = response
        this.appendChatMsg(response, 'assistant', '', false)
        TTSManager.speakChunk(1, response, Date.now().toString())
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, `本地模型调用失败: ${e}`)
      // On failure, reset lastSentQuery so the user can retry.
      this.lastSentQuery = ''
    }
  }

  private extractPayload(rawText: string): string | null {
    // 与 SystemChunk 内部 extractResponsePayload 相同逻辑
    // 或暴露为 SystemChunk 的静态方法供主程序调用
    const match = rawText.match(/<\/response>\s*([\s\S]*?)(?:<\/delegation>|$)/)
    return match ? match[1].trim() : null
  }

  build() {
    Column({ space: 0 }) {
      Flex({ direction: FlexDirection.Column, justifyContent: FlexAlign.Start }) {
        // 置顶信息
        Text(this.message)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .textAlign(TextAlign.Center)
          .width('100%')
          .margin({ top: 10 })

        Stack() {
          XComponent({
            id: 'camera_preview',
            type: 'surface',
            controller: this.myController
          })
            .onLoad(async () => {
              await this.initPermissions();
              this.CameraServiceManager.surfaceId = this.myController.getXComponentSurfaceId();
              hilog.info(DOMAIN, TAG, `xCompomnet initializing`)
              this.myController.setXComponentSurfaceSize({ surfaceWidth: 1920, surfaceHeight: 1080 })
              this.CameraServiceManager.cameraPreview();
            })
            .width('100%').height(250)
            .renderFit(RenderFit.RESIZE_CONTAIN)
            .backgroundColor(Color.Black)
            .borderRadius(15)

          // 右下角按钮
          Button('相机')
            .width(55)
            .height(30)
            .backgroundColor('rgba(128, 128, 128, 0.3)')
            .fontColor(Color.White)
            .borderRadius(10)
            .position({ x: '80%', y: '30%' }) // 根据实际布局调整百分比
            .onClick(() => {
              this.multiCameraPageController.open()
            })
        }

        // 模型选择栏
        Row({ space: 8 }) {
          Text('在线')
            .fontSize(12)
            .fontColor(this.useLocalModel ? '#999' : '#2196F3')
            .fontWeight(this.useLocalModel ? FontWeight.Normal : FontWeight.Bold)
          Toggle({ type: ToggleType.Switch, isOn: $$this.useLocalModel })
            .selectedColor('#4CAF50')
            .onChange((isOn: boolean) => {
              hilog.info(DOMAIN, TAG, `切换模型模式: ${isOn ? '本地' : '在线'}`)
            })
          Text('本地')
            .fontSize(12)
            .fontColor(this.useLocalModel ? '#4CAF50' : '#999')
            .fontWeight(this.useLocalModel ? FontWeight.Bold : FontWeight.Normal)

          Blank()

          Text(this.useLocalModel ? this.localModelStatus : '')
            .fontSize(11)
            .fontColor('#999')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
            .textAlign(TextAlign.End)
            .margin({ right: 4 })

          Button('管理')
            .fontSize(12)
            .height(28)
            .padding({ left: 10, right: 10 })
            .backgroundColor('#9E9E9E')
            .onClick(() => {
              this.modelManagerController.open()
            })
        }
        .width('100%')
        .height(36)
        .alignItems(VerticalAlign.Center)
        .margin({ top: 8 })

        // 显示输入信息
        Row() {
          SymbolGlyph($r('sys.symbol.mic'))
            .fontSize(14)
            .fontColor(this.AudioService.isRecording ? ['#FF3B30'] : ['#E4E7EB'])               // 红色麦克风
            .margin({ left: 10, right: 6 })

          Text(this.AudioService.resultText || '输入文本')
            .fontSize(12)
            .layoutWeight(1)                       // 占满剩余宽度
            .textAlign(TextAlign.Center)           // 在剩余空间内居中
            .margin({ right: 16 })                 // 补偿左侧图标宽度，让文本视觉居中
        }
        .width('100%')
        .height(30)
        .backgroundColor('#F5F5F5')
        .borderRadius(12)
        .margin({ top: 10 })

        // 显示回复信息
        Column() {
          Stack({ alignContent: Alignment.BottomEnd }) {
            Scroll(this.chatScroller) {
              Column() {
                ForEach(this.chatMessages, (msg: ChatMessage, index: number) => {
                  Row() {
                    if (msg.role === 'user') {
                      Blank().layoutWeight(1)
                    }
                    // 气泡
                    if (msg.delegation != '' && msg.delegationDone == true && !msg.content.includes('(已更新)')) {
                      Markdown({ controller: this.markdownController, text: msg.content })
                        .width('100%')
                        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                        .borderRadius(10)
                        .backgroundColor('#FFE0B2')
                        .constraintSize({ maxWidth: '90%' })
                    } else {
                      Text(msg.content)
                        .fontSize(14)
                        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                        .backgroundColor(msg.role === 'user' ? '#95EC69' : (msg.delegation != '' ? '#FFE0B2' : '#E4E7EB'))
                        .borderRadius(10)
                        .constraintSize({ maxWidth: '80%' })
                        .textAlign(TextAlign.Start)
                    }

                    // ★ delegation 状态指示器（只在 assistant 且有 delegation 时显示）
                    if (msg.role === 'assistant' && msg.delegation.length > 0) {
                      Row({ space: 6 }) {
                        if (!msg.delegationDone) {
                          LoadingProgress()
                            .width(16)
                            .height(16)
                            .color('#FF9800')
                        } else {
                          Stack() {
                            Circle({ width: 16, height: 16 })
                              .fill('#4CAF50')
                            Text('✓')
                              .fontSize(12)
                              .fontColor(Color.White)
                              .textAlign(TextAlign.Center)
                              .width(16)
                              .height(16)
                              .textAlign(TextAlign.Center)
                          }
                          .width(16)
                          .height(16)
                          .alignContent(Alignment.Center)
                        }
                      }
                      .padding({ left: 4, top: 4 })
                    }

                    if (msg.role === 'assistant') {
                      Blank().layoutWeight(1)
                    }
                  }
                  .width('100%')
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                }, (msg: ChatMessage, index: number) => `${index}_${msg.timestamp}_${msg.delegationDone}`)
              }
              .width('100%')
            }
            .width('100%')
            .height(350)
            .backgroundColor('#F5F5F5')
            .borderRadius(12)
            .margin({ top: 10 })
            .align(Alignment.TopStart)

            // ★ 固定停止 TTS 按钮（不随滚动）
            Button() {
              Text('■')
                .fontSize(14)
                .fontColor(Color.White)
            }
            .width(30)
            .height(30)
            .borderRadius(15)
            .backgroundColor('#FF3B30')
            .margin({ bottom: 14, right: 14 })
            .shadow({ radius: 8, color: 'rgba(0,0,0,0.3)', offsetX: 0, offsetY: 2 })
            .onClick(() => {
              TTSManager.stopImmediately()
            })
          }
          .width('100%')
        }
        .width('100%')
      }
      .translate({ y: -30 })
      .width('100%')
      .height('100%')
      .padding(20)
      .backgroundColor(Color.White)

      Button(this.taskStatus === 'vision' ? '停止服务' : '开始服务')
        .width('80%')
        .height(50)
        .position({ x: '50%', y: '93%' })  // 使用百分比定位
        .translate({ x: '-50%', y: 0 })    // 水平居中
        .backgroundColor(this.taskStatus === 'none' ? Color.Blue : Color.Red)
        .onClick(() => {
          if (this.taskStatus === 'none') {
            this.taskStatus = 'vision'
            this.chatMessages = []
            this.startVisionBotService()
          } else {
            this.taskStatus = 'none'
            TTSManager.stopImmediately()
            this.stopVisionBotService()
          }
        })
    }
  }

  private onDelegationComplete(taskId: string): void {
    // ★ 按 taskId 查找对应的消息
    const idx = this.chatMessages.findIndex((m: ChatMessage) => m.delegation === taskId)
    if (idx === -1) {
      hilog.warn(DOMAIN, TAG, `[Delegation] taskId ${taskId} not found in chatMessages`)
      return
    }

    // ArkTS @State 数组项属性变更不触发刷新，必须整体替换
    const oldMsg = this.chatMessages[idx]
    const newMsg: ChatMessage = {
      role: oldMsg.role,
      content: '(已更新)' + oldMsg.content,
      timestamp: oldMsg.timestamp,
      delegation: oldMsg.delegation,
      delegationDone: true,
    }

    // ★ 用 slice + 赋值整体替换数组引用，确保触发 @State 刷新
    const newArr: ChatMessage[] = this.chatMessages.slice()
    newArr[idx] = newMsg
    this.chatMessages = newArr   // 整体赋值新数组
  }

  private appendChatMsg(msg: string, role: 'user' | 'assistant', delegationID: string, needWait: boolean) {
    this.chatMessages.push({
      role: role,
      content: msg,
      timestamp: Date.now(),
      delegation: delegationID,
      delegationDone: needWait ? (delegationID=='') ? true : false : true
    })
    this.scrollChatToBottom()
  }

  private scrollChatToBottom() {
    // 等 ForEach 渲染完再滚
    setTimeout(() => {
      this.chatScroller.scrollEdge(Edge.Bottom);
    }, 50);
  }
}