import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import common from '@ohos.app.ability.common';
import camera from '@ohos.multimedia.camera';
import { fileIo as fs } from '@kit.CoreFileKit';
import hilog from '@ohos.hilog';
import speechRecognizer from '@hms.ai.speechRecognizer';
import promptAction from '@ohos.promptAction';
import audio from '@ohos.multimedia.audio'

import { AudioDeviceManager } from '../tools/audioManager'
import { ModelFileManager } from '../tools/modelFileManager'
import { TTSManager } from '../tools/ttsManager'
import { FingerDetector } from '../tools/fingerDetector'
import { transFileManager } from '../tools/transFileManager'
import { cameraServiceManager } from '../tools/cameraManager'
import MultiCameraPage from './MultiCameraPage'
import audioChannelPage from './audioChannelPage'

const TAG: string = 'mytest';
const DOMAIN: number = 0xFF00;
const TAG2: string = 'newtest';

interface ReplyFormat {
  id: string
  content: string
  error?: boolean
  timestamp: number
}

@Entry
@Component
struct Index {
  @State message: string = '指尖检测';
  @State isLoading: boolean = false;
  @State permissionGranted: boolean = false;
  @State isListening: boolean = false;
  @State isRecording: boolean = false;
  @State inputText: string = '';
  @State replyMsg: string = '' // message_out内容
  @State isCameraMuted: boolean = false
  @State taskStatus: string = 'none'
  @State @Watch('onCameraChanged') selectedCamera: number = 0
  @State CameraServiceManager: cameraServiceManager = new cameraServiceManager(
    {
      getInTask: () => this.inTask,
      getMessageManager: () => this.messageManager,
      getTaskStatus: () => this.taskStatus,
      getInputText: () => this.inputText,
      setInTask: (taskStatus: boolean) => { this.inTask = taskStatus },
      setMsg: (msg: string) => { this.message = msg }
    }
  )
  @State CurrentAudioDevice: audio.AudioDeviceDescriptor | undefined = undefined

  private isSpeaking: boolean = false
  private selectedDevice: audio.AudioDeviceDescriptor | undefined = undefined
  private timerId: number | null = null;
  private constActiveTimerId: number | null = null
  @Provide cameraManager: camera.CameraManager | null = null;
  private myController: XComponentController = new XComponentController();
  private asrEngine: speechRecognizer.SpeechRecognitionEngine | undefined = undefined
  private sessionId: string = 'voice2text' + Date.now()
  private audioCapturer: audio.AudioCapturer | null = null
  private audioStreamInfo: audio.AudioStreamInfo = {
    samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
    channels: audio.AudioChannel.CHANNEL_1,
    sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
    encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
  }
  private audioCapturerInfo: audio.AudioCapturerInfo = {
    source: audio.SourceType.SOURCE_TYPE_MIC,
    capturerFlags: 0
  }
  private audioCapturerOptions: audio.AudioCapturerOptions = {
    streamInfo: this.audioStreamInfo,
    capturerInfo: this.audioCapturerInfo
  }
  private context = getContext(this) as common.UIAbilityContext
  private replyFileDir: string = `${this.context.filesDir}/out/`
  private inTask: boolean = false
  private audioParam: speechRecognizer.AudioInfo = {
    audioType: 'pcm',
    sampleRate: 16000,
    soundChannel: 1,
    sampleBit: 16
  }
  private recognizerParams: speechRecognizer.StartParams = {
    sessionId: this.sessionId,
    audioInfo: this.audioParam
  }
  private multiCameraPageController: CustomDialogController = new CustomDialogController({
    builder: MultiCameraPage({ selectedCamera: $selectedCamera }),
    autoCancel: false,
    customStyle: true
  })
  private audioChannelPageController: CustomDialogController = new CustomDialogController({
    builder: audioChannelPage(),
    autoCancel: false,
    customStyle: true
  })
  private messageManager: transFileManager = new transFileManager({ getInTask: () => this.inTask })

  private onCameraChanged() {
    hilog.info(DOMAIN, TAG, `当前选择摄像头：${this.selectedCamera}`)
    this.CameraServiceManager.cameraPreview(this.selectedCamera)
  }
  /*
   初始化相关配置
   */
  async aboutToAppear() {
    await this.initPermissions()
    // 初始化模型
    // ModelFileManager.initModelFile();
    // 初始化相机服务
    this.cameraManager = await this.CameraServiceManager.initCamera()
    // 初始化asr
    this.initEngine()
    // 初始化录音设置
    this.initAudioStream()
    // 初始化tts
    TTSManager.initTtsEngine()
    // 初始化跨app通信文件夹
    this.messageManager.initAllFolder()
  }

  async initPermissions() {
    // 申请权限
    let permissionList: Array<Permissions> = [
      'ohos.permission.READ_MEDIA',
      'ohos.permission.WRITE_MEDIA',
      'ohos.permission.MICROPHONE',
      'ohos.permission.CAMERA',
      'ohos.permission.DISTRIBUTED_DATASYNC'
    ];
    let context = getContext(this) as common.UIAbilityContext;
    let atManager = abilityAccessCtrl.createAtManager();
    await atManager.requestPermissionsFromUser(context, permissionList).then((data) => {
      this.permissionGranted = true;
    });
  }

  // 初始化asr引擎
  private initEngine() {
    let extraParam: Record<string, Object> = { "locate": "CN", "recognizerMode": "short" };
    let initParamsInfo: speechRecognizer.CreateEngineParams = {
      language: 'zh-CN',
      online: 1,
      extraParams: extraParam
    };

    speechRecognizer.createEngine(initParamsInfo, (err: BusinessError, engine: speechRecognizer.SpeechRecognitionEngine) => {
      if (!err) {
        hilog.info(DOMAIN, TAG2, '引擎创建成功');
        this.asrEngine = engine
        this.setListener();
      } else {
        hilog.error(DOMAIN, TAG2, `引擎创建失败: ${err.message}`);
      }
    });
  }

  // 设置asr回调
  private setListener() {
    if (!this.asrEngine) return

    let listener: speechRecognizer.RecognitionListener = {
      onStart: (sessionId: string, eventMessage: string) => {
        hilog.info(DOMAIN, 'audioTest', `识别开始: ${sessionId}`)
      },
      onEvent: (sessionId: string, eventCode: number, eventMessage: string) => {
        hilog.info(DOMAIN, 'audioTest', `事件: ${eventCode} - ${eventMessage}`)
      },
      onResult: (sessionId: string, result: speechRecognizer.SpeechRecognitionResult) => {
        this.message = '聆听中'
        hilog.info(DOMAIN, 'audioTest', `识别结果: ${JSON.stringify(result)}`)
        if (result.result && result.result.trim() !== '') {
          // 修改为后续输入
          this.inputText = result.result
        }
      },
      onComplete: (sessionId: string, eventMessage: string) => {
        hilog.info(DOMAIN, 'audioTest', `识别完成: ${eventMessage}`)
        this.stopRecording()
        // 触发关键词检测
        const replyFile: string = this.taskStatus === 'retrieve'? this.replyFileDir + 'message_out_retrieve.json' : this.taskStatus === 'coach'? this.replyFileDir + 'message_out_aicoach_ques.json' :
        this.taskStatus === 'poker'? this.replyFileDir + 'message_out_aicard_ques.json' : ''
        if (this.inputText && this.inputText.length > 1) {
          if (replyFile === '') {
            hilog.error(DOMAIN, TAG, `轮询文件未设置成功`)
          }
          // 先删除之前的message_out
          if (hasFile(replyFile)) {
            fs.unlinkSync(replyFile)
          }
          if (this.taskStatus === 'coach') {
            this.messageManager.saveMessageOut(this.inputText, [], 'aicoach_ques')
          }
          if (this.taskStatus === 'poker') {
            this.messageManager.saveMessageOut(this.inputText, [], 'aicard_ques')
          }
          // 等待结果返回
          this.timerId = setInterval(() => {
            if (this.taskStatus === 'none') {
              clearInterval(this.timerId);
              this.timerId = null
            }
            // hilog.info(DOMAIN, TAG, `监听文件：${replyFile}`)
            if (hasFile(replyFile)) {
              const ReplyFileRaw = fs.readTextSync(replyFile)
              const ReplyData: ReplyFormat[] = JSON.parse(ReplyFileRaw)
              // 检查是否是有效的消息格式
              if (!ReplyData || !Array.isArray(ReplyData)) {
                hilog.error(DOMAIN, TAG, 'Message_out.json读取失败')
              }
              // ReplyData目前设计为只有一条消息
              const ReplyItem = ReplyData[0]
              this.replyMsg = ReplyItem.content
              TTSManager.speakChunk(1, this.replyMsg, Date.now().toString() + '_' + Math.random().toString(36).substr(2, 9))
              fs.unlinkSync(replyFile)
              this.inTask = false
              this.message = '已得到回复'
              this.inputText = ''
              this.startRecording()
              // 跳出轮询
              clearInterval(this.timerId);
              this.timerId = null
            } else {
              // 继续拍照
              if (this.taskStatus === 'retrieve') {
                this.CameraServiceManager.takePhoto()
              }
            }
          }, 1000); // 轮询间隔1s
        } else {
          if (this.taskStatus != 'none') {
            hilog.info(DOMAIN, 'audioTest', `识别完成: 未识别到有效结果，直接重启语音输入`)
            this.startRecording()
          }
        }
      },
      onError: (sessionId: string, errorCode: number, errorMessage: string) => {
        this.asrEngine?.finish(this.sessionId)
        hilog.error(DOMAIN, 'audioTest', `识别错误: ${errorCode} - ${errorMessage}`)
        this.asrEngine?.startListening(this.recognizerParams);
        hilog.info(DOMAIN, 'audioTest', `重启asr识别`)
      }
    };

    this.asrEngine.setListener(listener);
  }


  /*
   音频相关功能
  */
  private initAudioStream() {
    // 创建音频采集器
    audio.createAudioCapturer(this.audioCapturerOptions, (err, capturer) => {
      if (err) {
        hilog.error(DOMAIN, TAG2, `创建音频采集器失败: ${err.code}, ${err.message}`);
        this.isRecording = false;
        return;
      }

      this.audioCapturer = capturer;
    })

    AudioDeviceManager.refreshDevices()
    const devList = AudioDeviceManager.getDeviceList()
    if (devList) {
      const targetDev = devList.find(dev => dev.displayName === 'AI Glasses')
      if (targetDev) {
        AudioDeviceManager.selectInputDevice(targetDev)
      }
    }
  }

  private startRecording() {
    if (!this.asrEngine) {
      promptAction.showToast({ message: '引擎未就绪', duration: 2000, bottom: 200})
      return
    }

    if (this.isRecording) return
    this.isRecording = true

    // 开始识别会话
    try {
      hilog.info(DOMAIN, TAG2, '录音启动')
      this.asrEngine.startListening(this.recognizerParams);
    } catch (err) {
      hilog.error(DOMAIN, TAG2, `启动识别失败: ${err.message}`)
      this.isRecording = false;
      return;
    }

    this.CurrentAudioDevice = AudioDeviceManager.getCurrentDevice()
    // 启动采集
    if (this.audioCapturer) {
      // 设置音频数据回调
      this.audioCapturer.on('readData', (buffer: ArrayBuffer) => {
        if (this.isRecording && this.asrEngine) {
          // 将音频数据写入识别引擎\
          // hilog.info(DOMAIN, 'audioTest', '监听到语音输入');
          let uint8Array = new Uint8Array(buffer);
          this.asrEngine.writeAudio(this.sessionId, uint8Array);
        }
      });

      this.audioCapturer.start((err: BusinessError) => {
        if (err) {
          hilog.error(DOMAIN, TAG2, '启动录音失败');
          this.isRecording = false;
        } else {
          hilog.info(DOMAIN, TAG2, '录音已开始');
        }
      });
    }
  }

  private stopRecording() {
    // 结束识别
    if (this.asrEngine) {
      try {
        this.asrEngine.finish(this.sessionId);
      } catch (err) {
        hilog.error(DOMAIN, TAG2, `结束识别失败: ${err.message}`);
      }
    }

    if (!this.isRecording) return;
    this.isRecording = false;

    // 停止音频采集
    if (this.audioCapturer) {
      if (this.audioCapturer.state.valueOf() === audio.AudioState.STATE_RUNNING) {
        this.audioCapturer.stop((err: BusinessError) => {
          if (!err) {
            hilog.info(DOMAIN, TAG2, '录音已停止');
          }
        });
      }
    }
  }

  private releaseAudioStream() {
    // 释放采集器
    if (this.audioCapturer) {
      this.audioCapturer.release((err: BusinessError) => {
        this.isRecording = false
        if (!err) {
          hilog.info(DOMAIN, TAG2, '采集器已释放');
        }
      });
    }
  }


  /*
   页面相关内容
   */
  async onPageHide() {
    await this.CameraServiceManager.releaseCamera()
    this.isCameraMuted = true
    this.stopRecording()
    this.taskStatus = 'none'
  }

  onPageShow(): void {
    if (this.isCameraMuted) {
      this.CameraServiceManager.cameraPreview()
    }
    this.isCameraMuted = false
    this.message = '请选择你的任务'
  }

  async aboutToDisappear() {
    await this.CameraServiceManager.releaseCamera();
    if (this.CameraServiceManager.resPixelMap) {
      this.CameraServiceManager.resPixelMap.release();
    }
    this.stopRecording()
    this.releaseAudioStream()
    if (this.asrEngine) {
      this.asrEngine.shutdown()
      this.asrEngine = undefined
    }
    TTSManager.clearTTS()
    this.messageManager.clearFolder(`${this.context.filesDir}/assets`)
    this.messageManager.clearFolder(`${this.context.filesDir}/in`)
  }

  build(): void {
    Column({ space: 0 }) {
      Flex({ direction: FlexDirection.Column, justifyContent: FlexAlign.SpaceBetween }) {
        // 显示当前状态信息
        Text(this.message)
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .textAlign(TextAlign.Center)
          .width('100%')
          .margin({ top: 10 })

          Scroll() {
            Column() {
              // 显示原始图片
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
                  .width(300)
                  .height(250)
                  .backgroundColor(Color.Black)

                // 右下角按钮
                Button('相机')
                  .width(55)
                  .height(30)
                  .backgroundColor('rgba(128, 128, 128, 0.3)')
                  .fontColor(Color.White)
                  .borderRadius(10)
                  .position({ x: '70%', y: '37%' }) // 根据实际布局调整百分比
                  .onClick(() => {
                    this.multiCameraPageController.open()
                  })
              }

              // 显示输入文字
              Column() {
                if (!this.inputText) {
                  Text('输入文本')
                    .fontSize(12)
                    .textAlign(TextAlign.Center)
                    .width('100%')
                } else {
                  Text(this.inputText)
                    .fontSize(12)
                    .textAlign(TextAlign.Center)
                    .width('100%')
                }
              }
              .width(300)
              .height(30)
              .backgroundColor(Color.White)
              .border({ width: 1, color: Color.Gray })
              .margin({ top: 10 })

              // 显示过程信息
              if (this.CameraServiceManager.resPixelMap) {
                Image(this.CameraServiceManager.resPixelMap)
                  .width(300)
                  .height(200)
                  .objectFit(ImageFit.Contain)
                  .border({ width: 1, color: Color.Green })
                  .margin({ top: 10 })
              } else {
                Column() {
                  Text('处理后信息将显示在这里')
                    .fontSize(16)
                    .textAlign(TextAlign.Center)
                    .width('100%')
                    .margin({ top: 90 })
                }
                .width(300)
                .height(200)
                .backgroundColor(Color.White)
                .border({ width: 1, color: Color.Gray })
                .margin({ top: 10 })
              }

              // 显示输出文字
              Scroll() {
                Column() {
                  if (!this.replyMsg) {
                    Text('输出文本')
                      .fontSize(10)
                      .textAlign(TextAlign.Center)
                      .width('100%')
                  } else {
                    Text(this.replyMsg)
                      .fontSize(10)
                      .textAlign(TextAlign.Center)
                      .width('100%')
                  }
                }
                .width('100%')
              }
              .width(300)
              .height(100)
              .backgroundColor(Color.White)
              .border({ width: 1, color: Color.Gray })
              .margin({ top: 10 })
            }
            .width('100%')
          }
          .scrollBar(BarState.Auto) // 可选：设置滚动条状态
          .scrollable(ScrollDirection.Vertical) // 设置滚动方向为垂直

        // 权限提示
        if (!this.permissionGranted) {
          Text('需要文件访问权限才能运行指尖检测')
            .fontSize(14)
            .fontColor(Color.Red)
            .textAlign(TextAlign.Center)
            .width('100%')
            .margin({ top: 10 })
        }

        // 找物启动按钮
        Row() {
          Button(this.taskStatus === 'retrieve' ? '停止找物' : '开始找物')
            .width(150)
            .height(50)
            .backgroundColor(this.taskStatus === 'none' ? Color.Blue :
              this.taskStatus === 'retrieve' ? Color.Red : Color.Gray)
            .enabled(this.taskStatus === 'none' || this.taskStatus === 'retrieve')
            .onClick(() => {
              if (this.taskStatus === 'retrieve') {
                this.taskStatus = 'none'
                if (!this.isLoading && this.permissionGranted) {
                  this.stopRecording()
                  this.message = '选择你的任务'
                }
              } else {
                this.taskStatus = 'retrieve'
                this.message = '找物助手工作中'
                this.startRecording()
              }
            })

          // coach启动按钮
          Button(this.taskStatus === 'coach' ? '停止训练' : '开始训练')
            .width(150)
            .height(50)
            .backgroundColor(this.taskStatus === 'none' ? Color.Blue :
              this.taskStatus === 'coach' ? Color.Red : Color.Gray)
            .enabled(this.taskStatus === 'none' || this.taskStatus === 'coach')
            .onClick(() => {
              if (this.taskStatus === 'coach') {
                this.taskStatus = 'none'
                this.stopRecording()
                clearInterval(this.constActiveTimerId)
                this.constActiveTimerId = null
                this.message = '选择你的任务'
              } else {
                this.taskStatus = 'coach'
                this.message = 'ai教练工作中'
                const constReplyFile: string = this.replyFileDir + 'message_out_aicoach_proactive.json'
                // 先删除之前的message_out
                if (hasFile(constReplyFile)) {
                  fs.unlinkSync(constReplyFile)
                }
                // 等待结果返回
                this.constActiveTimerId = setInterval(() => {
                  // hilog.info(DOMAIN, TAG, `监听文件：${replyFile}`)
                  if (hasFile(constReplyFile)) {
                    const constReplyFileRaw = fs.readTextSync(constReplyFile)
                    const constReplyData: ReplyFormat[] = JSON.parse(constReplyFileRaw)
                    // 检查是否是有效的消息格式
                    if (!constReplyData || !Array.isArray(constReplyData)) {
                      hilog.error(DOMAIN, TAG, 'Message_out.json读取失败')
                    }
                    // ReplyData目前设计为只有一条消息
                    const constReplyItem = constReplyData[0]
                    this.replyMsg = constReplyItem.content
                    TTSManager.speakChunk(1, this.replyMsg,
                      Date.now().toString() + '_' + Math.random().toString(36).substr(2, 9))
                    fs.unlinkSync(constReplyFile)
                  }
                }, 1500)
                this.CameraServiceManager.videoStream()
                this.startRecording()
              }
            })
        }
        .width('100%')  // 设置Row占满全宽
        .justifyContent(FlexAlign.SpaceBetween)  // 两端对齐
        .padding(20)
        .margin({ top: 15 })


        // 打牌启动按钮
        // Button(this.taskStatus === 'poker'? '结束打牌' : '开始打牌')
        //   .width(150)
        //   .height(50)
        //   .backgroundColor(this.taskStatus === 'none' ? Color.Blue : this.taskStatus === 'poker' ? Color.Red : Color.Gray)
        //   .enabled(this.taskStatus === 'none' || this.taskStatus === 'poker')
        //   .onClick(() => {
        //     if (this.taskStatus === 'poker') {
        //       this.taskStatus = 'none'
        //       this.message = '选择你的任务'
        //       this.stopRecording()
        //     } else {
        //       this.taskStatus = 'poker'
        //       this.message = 'ai教练工作中'
        //       this.CameraServiceManager.videoStream()
        //       this.startRecording()
        //     }
        //   })
        Button(this.CurrentAudioDevice? this.CurrentAudioDevice.displayName : '选择设备')
          .width(150)
          .height(50)
          .backgroundColor('rgba(128, 128, 128, 0.8)')
          .fontColor(Color.White)
          .onClick(() => {
            this.audioChannelPageController.open()
          })
      }
      .translate({ y: -30 })
      .width('100%')
      .height('100%')
      .padding(20)
      .backgroundColor(Color.White)
    }
  }
}

export function hasFile(filePath: string): boolean {
  try {
    const stat = fs.statSync(filePath);
    return stat.isFile();
  } catch {
    return false;
  }
}