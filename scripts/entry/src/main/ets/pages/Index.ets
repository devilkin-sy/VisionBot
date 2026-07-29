import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import common from '@ohos.app.ability.common';
import hilog from '@ohos.hilog';
import camera from '@ohos.multimedia.camera';

import { AudioDeviceManager } from '../tools/audioDeviceManager'
import { TTSManager } from '../tools/ttsManager'
import { cameraServiceManager } from '../tools/cameraManager'
import { audioService } from '../tools/audioService'
import MultiCameraPage from './MultiCameraPage'
import { OpenAICompatProvider } from '../tools/OpenAICompatProvider'
import { SystemChunk } from '../tools/systemChunk'
import {
  MAIN_MAX_TOKENS, MAIN_TEMPERATURE, MAIN_TOP_P, MAIN_TOP_K,
  MAIN_REPETITION_PENALTY, MAIN_PRESENCE_PENALTY
} from '../tools/systemChunkConstants'

const TAG: string = 'MainPage';
const DOMAIN: number = 0xFF00;

interface LMConfig {
  vl_8b_url: string;
  vl_8b_api_key: string;
  vl_8b_model_name: string;
  summarize_url: string;
  summarize_api_key: string;
  summarize_model_name: string;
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
    onSpeechDetected: () => {
      TTSManager.stopImmediately();
    }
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
  private onCameraChanged() {
    hilog.info(DOMAIN, TAG, `当前选择摄像头：${this.selectedCamera}`)
    this.CameraServiceManager.cameraPreview(this.selectedCamera)
  }
  private vlProvider: OpenAICompatProvider = new OpenAICompatProvider(
    'EMPTY',
    'https://u740374-90fc-3ce04d45.westb.seetacloud.com:8443/v1'
  )
  private vlModel: string = 'JoyAI-VL-Interaction-Preview'

  // 函数定义
  async aboutToAppear() {
    await this.initPermissions()
    this.cameraManager = await this.CameraServiceManager.initCamera()
    TTSManager.initTtsEngine()
    this.AudioService.initAudioService()
  }

  async aboutToDisappear() {
    TTSManager.stopImmediately()
    await this.CameraServiceManager.releaseCamera();
    TTSManager.clearTTS()
    this.AudioService.releaseAudioService()
  }

  onPageShow(): void {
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
    this.startTime = Date.now()
    this.CameraServiceManager.videoStream(1000)
    this.setServiceLoop(1000)
    this.AudioService.startRecording()
  }

  private async stopVisionBotService() {
    this.CameraServiceManager.clearVideoStream()
    this.clearServiceLoop()
    await this.AudioService.stopRecording()
  }

  private async setServiceLoop(loopTime: number = 1000) {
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
      hilog.info(DOMAIN, TAG, `循环开始: ${new Date(loopStart).toISOString()}`)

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
          hilog.info(DOMAIN, TAG, `获取输入文本: ${curText}`)
          this.dataCenter?.appendFrame(curImgPack.img, timeFormat, curText)

          await this.callMainModel(timeFormat)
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
    if (this.serviceLoopId != -1) {
      this.AudioService.clearText()
      clearInterval(this.serviceLoopId)
      this.serviceLoopId = -1
    }
  }

  private async callMainModel(timeFormat: string) {
    if (!this.dataCenter) {
      hilog.error(DOMAIN, TAG, 'dataCenter未初始化')
      return
    }
    if (!this.dataCenter.hasCurrentQuery()) {
      this.dataCenter.appendAssistantResponse('</silence>', timeFormat)
      return
    }
    await this.dataCenter.prepareForInference()
    const messages = this.dataCenter.buildMessages()
    hilog.info(DOMAIN, TAG, `获取模型输入成功: ${messages[messages.length-1].content}`)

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
      const response = await this.vlProvider.chatRaw(
        messages, this.vlModel, options, extraBody
      )

      hilog.info(DOMAIN, TAG, `获得模型回复：${response.content}`)

      // 9. 写回数据中心
      this.dataCenter.appendAssistantResponse(response.content, timeFormat)

      // 10. 提取播报文本 -> TTS
      const payload = this.extractPayload(response.content)
      if (payload !== null && payload.length > 0) {
        this.replyMsg = payload
        TTSManager.speakChunk(1, payload, Date.now().toString())
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, `VL call failed: ${e}`)
      this.dataCenter.appendAssistantResponse('</silence>', timeFormat)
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

        // 显示输入信息
        Column() {
          if (!this.AudioService.resultText) {
            Text('输入文本')
              .fontSize(12)
              .textAlign(TextAlign.Center)
              .width('100%')
          } else {
            Text(this.AudioService.resultText)
              .fontSize(12)
              .textAlign(TextAlign.Center)
              .width('100%')
          }
        }
        .width('100%')
        .height(30)
        .backgroundColor(Color.White)
        .border({ width: 1, color: Color.Gray })
        .margin({ top: 10 })

        // 显示回复信息
        Column() {
          Text(this.replyMsg)
            .fontSize(12)
            .textAlign(TextAlign.Center)
            .width('100%')
        }
        .width('100%')
        .height(150)
        .backgroundColor(Color.White)
        .border({ width: 1, color: Color.Gray })
        .margin({ top: 10 })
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
            this.startVisionBotService()
          } else {
            this.taskStatus = 'none'
            TTSManager.stopImmediately()
            this.stopVisionBotService()
          }
        })
    }
  }
}