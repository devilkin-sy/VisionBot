import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import common from '@ohos.app.ability.common';
import camera from '@ohos.multimedia.camera';
import media from '@ohos.multimedia.media';
import prompt from '@ohos.prompt';
import { fileIo, fileIo as fs } from '@kit.CoreFileKit';
import image from '@ohos.multimedia.image';
import hilog from '@ohos.hilog';
import { tag } from '@kit.ConnectivityKit';
import speechRecognizer from '@hms.ai.speechRecognizer';
import promptAction from '@ohos.promptAction';
import audio from '@ohos.multimedia.audio'

import { AudioDeviceManager } from '../tools/audioManager'
import { ModelFileManager } from '../tools/modelFileManager'
import { TTSManager } from '../tools/ttsManager'
import { FingerDetector } from '../tools/fingerDetector'
import MultiCameraPage from './MultiCameraPage'

const TAG: string = 'mytest';
const DOMAIN: number = 0xFF00;
const TAG2: string = 'newtest';

interface ImageInfo {
  path: string
  mime?: string
}

interface MessageOut {
  id: string
  task: string
  content?: string
  images?: ImageInfo[]
  timestamp: number
}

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
  // @State processedImage: string = '';
  @State resPixelMap: PixelMap | null = null;
  @State isLoading: boolean = false;
  @State permissionGranted: boolean = false;
  @State isListening: boolean = false;
  @State isRecording: boolean = false;
  @State inputText: string = '';
  @State replyMsg: string = '' // message_out内容
  @State isCameraMuted: boolean = false
  @State taskStatus: string = 'none'
  @State @Watch('onCameraChanged') selectedCamera: number = 0

  private surfaceId: string = '';
  private timerId: number | null = null;
  private videoId: number | null = null;
  @Provide cameraManager: camera.CameraManager | null = null;
  private cameraInput: camera.CameraInput | null = null;
  private photoOutput: camera.PhotoOutput | null = null;
  private previewOutput: camera.PreviewOutput | null = null;
  private session: camera.PhotoSession | undefined = undefined;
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
  private messageFileDir: string = `${this.context.filesDir}/in/`
  private replyFileDir: string = `${this.context.filesDir}/out/`
  private inTask: boolean = false
  private curId: number = Date.now()
  private imgList: string[] = []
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
    builder: MultiCameraPage({ selectedCamera: $selectedCamera}),
    autoCancel: false,
    customStyle: true
  })
  private onCameraChanged() {
    this.cameraPreview(this.selectedCamera)
  }

  /*
   初始化相关配置
   */
  async aboutToAppear() {
    await this.initPermissions();
    // 初始化模型
    // ModelFileManager.initModelFile();
    // 初始化相机服务
    await this.initCamera();
    this.initEngine();
    TTSManager.initTtsEngine()
    // 设置音频输出设备，优先眼镜
    await AudioDeviceManager.refreshDevices()
    hilog.info(DOMAIN, TAG, `可用设备: ${AudioDeviceManager.getDeviceList()}`)
    const deviceList = AudioDeviceManager.getDeviceList()
    // 找一下deviceList里面眼镜设备对应的displayname，到下面做查找
    const targetDevice = deviceList.find(device => device.displayName === 'AI Glasses')
    if (targetDevice) {
      AudioDeviceManager.selectInputDevice(targetDevice)
    }

    if (!fs.accessSync(`${this.context.filesDir}/assets`)) {
      fs.mkdirSync(`${this.context.filesDir}/assets`); // 创建文件夹
    }
    this.clearFolder(`${this.context.filesDir}/assets`)
    if (!fs.accessSync(`${this.context.filesDir}/in`)) {
      fs.mkdirSync(`${this.context.filesDir}/in`); // 创建文件夹
    }
    this.clearFolder(`${this.context.filesDir}/in`)
    if (!fs.accessSync(`${this.context.filesDir}/out`)) {
      fs.mkdirSync(`${this.context.filesDir}/out`); // 创建文件夹
    }
    this.clearFolder(`${this.context.filesDir}/out`)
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

  // 初始化相机
  async initCamera() {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      // this.cameraManager = await camera.getCameraManager(context);
      this.cameraManager = await camera.getCameraManager(context)
      hilog.info(DOMAIN, TAG, `相机服务初始化成功`);
    } catch (error) {
      prompt.showToast({message: '相机服务初始化失败'});
      hilog.error(DOMAIN, TAG, `相机服务初始化失败`);
    }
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
            this.saveMessageOut(this.inputText, [], 'aicoach_ques')
          }
          if (this.taskStatus === 'poker') {
            this.saveMessageOut(this.inputText, [], 'aicard_ques')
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
              TTSManager.speakChunk(this.replyMsg, Date.now().toString() + '_' + Math.random().toString(36).substr(2, 9))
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
                this.takePhoto()
              }
            }
          }, 1000); // 轮询间隔1s
        } else {
          hilog.info(DOMAIN, 'audioTest', `识别完成: 未识别到有效结果，直接重启语音输入`)
          this.startRecording()
        }
      },
      onError: (sessionId: string, errorCode: number, errorMessage: string) => {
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

    // 创建音频采集器
    audio.createAudioCapturer(this.audioCapturerOptions, (err, capturer) => {
      if (err) {
        hilog.error(DOMAIN, TAG2, `创建音频采集器失败: ${err.code}, ${err.message}`);
        this.isRecording = false;
        return;
      }

      this.audioCapturer = capturer;

      // 设置音频数据回调
      this.audioCapturer.on('readData', (buffer: ArrayBuffer) => {
        if (this.isRecording && this.asrEngine) {
          // 将音频数据写入识别引擎\
          // hilog.info(DOMAIN, 'audioTest', '监听到语音输入');
          let uint8Array = new Uint8Array(buffer);
          this.asrEngine.writeAudio(this.sessionId, uint8Array);
        }
      });

      // 启动采集
      this.audioCapturer.start((err: BusinessError) => {
        if (err) {
          hilog.error(DOMAIN, TAG2, '启动录音失败');
          this.isRecording = false;
        } else {
          hilog.info(DOMAIN, TAG2, '录音已开始');
        }
      });
    });
  }

  private stopRecording() {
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

      // 释放采集器
      this.audioCapturer.release((err: BusinessError) => {
        if (!err) {
          hilog.info(DOMAIN, TAG2, '采集器已释放');
        }
      });
    }

    // 结束识别
    if (this.asrEngine) {
      try {
        this.asrEngine.finish(this.sessionId);
      } catch (err) {
        hilog.error(DOMAIN, TAG2, `结束识别失败: ${err.message}`);
      }
    }
  }


  /*
   相机与图像处理
  */
  async releaseCamera() {
    try {
      if (this.previewOutput) {
        await this.previewOutput.stop();
        await this.previewOutput.release()
        this.previewOutput = null
      }
      if (this.photoOutput) {
        await this.photoOutput.release()
        this.photoOutput = null
      }
      if (this.cameraInput) {
        await this.cameraInput.close()
        this.cameraInput = null
      }
      if (this.session) {
        await this.session.release()
        this.session = undefined
      }
      hilog.info(DOMAIN, TAG, `releaseCamera success`)
    } catch (err) {
      hilog.error(DOMAIN, TAG, `releaseCamera fail err: ${err.message}, ${err.code}`)
    }
  }

  async cameraPreview(selectDev?: number) {
    hilog.info(DOMAIN, 'multi', `预览id: ${this.sessionId}, 是否选择输入设备${selectDev}`)
    await this.releaseCamera();
    if (!this.cameraManager) {
      hilog.warn(DOMAIN, TAG, `相机服务尚未初始化`);
      return;
    }

    try {
      this.cameraManager.on('cameraStatus', (err, cameraStatusInfo) => {})
      const cameras = this.cameraManager.getSupportedCameras();
      hilog.info(DOMAIN, TAG, `可用摄像机数量: ${cameras.length}`);

      if (!selectDev) {
        selectDev = 0
      }
      const cameraDevice = cameras[selectDev]
      this.cameraInput = this.cameraManager.createCameraInput(cameraDevice);
      await this.cameraInput.open().then(() => {
        hilog.info(DOMAIN, TAG, `cameraInput开启成功`);
      }).catch((err: Error) => {
        hilog.error(DOMAIN, TAG, `cameraInput开启失败: ${err}`)
        return;
      })

      let outputCapability = this.cameraManager.getSupportedOutputCapability(cameraDevice, camera.SceneMode.NORMAL_PHOTO);
      if (!outputCapability || outputCapability.previewProfiles.length === 0) {
        hilog.error(DOMAIN, TAG, `没有支持的预览项目`);
        return;
      }
      const supportResolution = outputCapability.previewProfiles.map(p =>
        `${p.size.width}x${p.size.height}`
      );
      hilog.info(DOMAIN, TAG, `该相机支持的分辨率: ${supportResolution}`);
      // 相机默认分辨率为480*480
      let targetPreviewProfile = outputCapability.previewProfiles.find((profile) => {
        return profile.size.height === 1080 && profile.size.width === 1920;
      }) || outputCapability.previewProfiles[0];
      let targetPhotoProfile = outputCapability.photoProfiles.find((profile) => {
        return profile.size.height === 1080 && profile.size.width === 1920;
      }) || outputCapability.photoProfiles[0];
      hilog.info(DOMAIN, TAG, `选择预览分辨率: ${targetPreviewProfile.size.width}x${targetPreviewProfile.size.height}, format: ${targetPreviewProfile.format}`)
      hilog.info(DOMAIN, TAG, `选择拍照分辨率: ${targetPhotoProfile.size.width}x${targetPhotoProfile.size.height}, format: ${targetPreviewProfile.format}`)

      this.previewOutput = this.cameraManager.createPreviewOutput(targetPreviewProfile, this.surfaceId)
      this.photoOutput = this.cameraManager.createPhotoOutput(targetPhotoProfile)

      this.setPreviewOutputCb(this.previewOutput)
      this.setPhotoOutputCb(this.photoOutput);

      this.session = this.cameraManager.createSession(camera.SceneMode.NORMAL_PHOTO) as camera.PhotoSession;
      if (!this.session) {
        hilog.error(DOMAIN, TAG, 'session is null');
        return;
      }
      // 开始配置会话。
      this.session.beginConfig();
      // 添加相机设备输入。
      hilog.info(DOMAIN, TAG, `是否可添加input：${this.session.canAddInput(this.cameraInput)}`)
      this.session.addInput(this.cameraInput);
      // 添加预览流输出。
      hilog.info(DOMAIN, TAG, `是否可添加preview：${this.session.canAddOutput(this.previewOutput)}`)
      this.session.addOutput(this.previewOutput);
      // 添加照片流输出。
      hilog.info(DOMAIN, TAG, `是否可添加input：${this.session.canAddOutput(this.photoOutput)}`)
      this.session.addOutput(this.photoOutput);
      // 提交会话配置。
      await this.session.commitConfig();
      // 开始启动已配置的输入输出流。
      await this.session.start();

      hilog.info(DOMAIN, TAG, `相机预览启动成功`);
    } catch (error) {
      hilog.error(DOMAIN, TAG, `启动相机预览失败: ${error.message}, ${error.code}`);
    }
  }

  setPreviewOutputCb(previewOutput: camera.PreviewOutput) {
    previewOutput.on('frameStart', (err: BusinessError) => {
      if (err !== undefined && err.code !== 0) {
        hilog.error(DOMAIN, TAG, `Preview frame error: ${err}`);
      }
      hilog.info(DOMAIN, TAG, 'Preview frame started');
    });

    previewOutput.on('frameEnd', () => {
      hilog.info(DOMAIN, TAG, '预览帧结束');
    });

    previewOutput.on('error', (error) => {
      hilog.error(DOMAIN, TAG, `预览流错误: ${JSON.stringify(error)}`);
    });
  }

  async setPhotoOutputCb(photoOutput: camera.PhotoOutput) {
    // 拍照获取图片
    photoOutput.on('photoAvailable', (errCode: BusinessError, photo: camera.Photo): void => {
      hilog.info(DOMAIN, TAG, '开始执行拍照任务');
      if (errCode || photo === undefined) {
        hilog.error(DOMAIN, TAG, `执行拍照失败: ${errCode}}`);
      }
      let imageObj: image.Image = photo.main;
      imageObj.getComponent(image.ComponentType.JPEG, (errCode: BusinessError, component: image.Component): void => {
        hilog.info(DOMAIN, TAG, '获取图片中');
        if (errCode || component === undefined) {
          hilog.error(DOMAIN, TAG, `获取图片失败: ${errCode}`);
        }
        let buffer: ArrayBuffer;
        if (component.byteBuffer) {
          buffer = component.byteBuffer;

          const imageSource: image.ImageSource = image.createImageSource(buffer);
          const imageInfo: image.ImageInfo = imageSource.getImageInfoSync();

          imageSource.createPixelMap({
            desiredPixelFormat: image.PixelMapFormat.BGRA_8888,
            desiredSize: {
              width: imageInfo.size.width,
              height: imageInfo.size.height
            },
            rotate: 0
          }).then(async (pm) => {
            // 暂时不用指尖检测特性
            // this.processImage(pm, imageInfo.size.width, imageInfo.size.height);
            this.resPixelMap = pm
            const imgName = await this.savePixelMapAsJpg(pm)
            if (this.taskStatus === 'retrieve') {
              if (this.inTask) {
                await this.saveMessageOut('', [imgName], 'retrieve')
              } else {
                await this.saveMessageOut(this.inputText, [imgName], 'retrieve')
                this.inTask = true
              }
            } else if (this.taskStatus === 'coach') {
              // 健身教练每10s传一次图片
              this.imgList.push(imgName)
              if (this.imgList.length >= 20) {
                await this.saveMessageOut('', this.imgList, 'aicoach_imgs')
                this.imgList = []
              }
            } else if (this.taskStatus === 'poker') {
              // 打牌助手每3s传一次图片
              this.imgList.push(imgName)
              if (this.imgList.length >= 6) {
                await this.saveMessageOut('', this.imgList, 'aicard_imgs')
                this.imgList = []
              }
            }
          }).finally(() => {
            imageSource.release();
            imageObj.release();
          })
          hilog.info(DOMAIN, TAG, '图片获取完成');
        } else {
          hilog.error(DOMAIN, TAG, 'Buffer为空');
        }
      });
    });
  }

  async takePhoto() {
    try {
      let photoSettings: camera.PhotoCaptureSetting = {
        quality: camera.QualityLevel.QUALITY_LEVEL_MEDIUM,
        rotation: camera.ImageRotation.ROTATION_0,
      };

      if (!this.photoOutput) {
        hilog.error(DOMAIN, TAG, `照片输出接口未定义`);
      }
      else {
        await this.photoOutput.capture(photoSettings);
      }
      this.message = '找寻中';

    } catch (error) {
      this.message = '拍照失败';
      hilog.error(DOMAIN, TAG, `拍照失败: ${error.message}`);
    }
  }

  videoStream() {
    try {
      let photoSettings: camera.PhotoCaptureSetting = {
        quality: camera.QualityLevel.QUALITY_LEVEL_MEDIUM,
        rotation: camera.ImageRotation.ROTATION_0,
      };

      if (!this.photoOutput) {
        hilog.error(DOMAIN, TAG, `照片输出接口未定义`);
      }
      else {
        this.videoId = setInterval(() => {
          if (this.taskStatus === 'coach' || this.taskStatus === 'poker') {
            this.photoOutput?.capture(photoSettings);
          } else {
            // 跳出轮询
            clearInterval(this.videoId);
            this.videoId = null
          }
        }, 500); // 轮询间隔1s
      }

    } catch (error) {
      this.message = '拍照失败';
      hilog.error(DOMAIN, TAG, `拍照失败: ${error.message}`);
    }
  }


  /*
   跨app/设备间通信
   */
  async savePixelMapAsJpg(pixelMap: image.PixelMap): Promise<string> {
    const imagePacker = image.createImagePacker(); // 创建编码器
    const packOpts: image.PackingOption = {
      format: 'image/jpeg', // 指定JPG格式
      quality: 75,          // 压缩质量（1-100）
      desiredDynamicRange: image.PackingDynamicRange.AUTO // HDR自适应
    };
    const fileName = `res_img_${Date.now()}.jpg`
    const filePath = `${this.context.filesDir}/assets/${fileName}`
    try {
      if (hasFile(filePath)) {
        fs.unlinkSync(filePath)
        hilog.info(DOMAIN, TAG2, '原文件已删除');
      }
      // Step 1: 将PixelMap编码为ArrayBuffer
      const jpgData: ArrayBuffer = await imagePacker.packToData(pixelMap, packOpts);

      // Step 2: 创建/覆盖目标文件
      const file = await fs.open(filePath,
        fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.READ_WRITE
      );
      // Step 3: 写入数据并关闭文件
      await fs.write(file.fd, jpgData);
      await fs.close(file);
      hilog.info(DOMAIN, TAG2, 'JPG文件保存成功');
      return fileName
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG2, `保存失败！错误码: ${err.code}, 原因: ${err.message}`);
      return ''
    }
  }

  async saveMessageOut(chatMessage: string, imgNameList: string[], task: string) {
    try {
      const timeStamp = Date.now()
      if (!this.inTask) {
        this.curId = Date.now()
      }
      const msg2save: MessageOut = {
        id: `task_${task}_${this.curId}`,
        task: task,
        content: chatMessage,
        timestamp: timeStamp
      }

      let imgInfoList: ImageInfo[] = []
      for (const imgName of imgNameList) {
        const imgInfo: ImageInfo = {
          path: imgName,
          mime: 'image/jpeg'
        }
        imgInfoList.push(imgInfo)
      }
      msg2save.images = imgInfoList

      // 保存message_out.json
      const outputContent = JSON.stringify([msg2save])
      const messageFile = `${this.messageFileDir}message_in_${timeStamp}.json`
      if (hasFile(messageFile)) {
        fs.unlinkSync(messageFile)
      }
      let outFile = fs.openSync(messageFile, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE)
      fs.writeSync(outFile.fd, outputContent)
      fs.closeSync(outFile)
    } catch (error) {
      console.error('Failed to save message_out.json:', error)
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

  /*
   页面相关内容
   */
  async onPageHide() {
    await this.releaseCamera()
    this.isCameraMuted = true
    this.stopRecording()
    this.taskStatus = 'none'
  }

  onPageShow(): void {
    if (this.isCameraMuted) {
      this.cameraPreview()
    }
    this.isCameraMuted = false
    this.message = '请选择你的任务'
  }

  async aboutToDisappear() {
    await this.releaseCamera();
    if (this.resPixelMap) {
      this.resPixelMap.release();
    }
    this.stopRecording()
    if (this.asrEngine) {
      this.asrEngine.shutdown()
      this.asrEngine = undefined
    }
    TTSManager.clearTTS()
    this.clearFolder(`${this.context.filesDir}/assets`)
    this.clearFolder(`${this.context.filesDir}/in`)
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
                    this.surfaceId = this.myController.getXComponentSurfaceId();
                    hilog.info(DOMAIN, TAG, `xCompomnet initializing`)
                    this.myController.setXComponentSurfaceSize({ surfaceWidth: 1920, surfaceHeight: 1080 })
                    this.cameraPreview();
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
              if (this.resPixelMap) {
                Image(this.resPixelMap)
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
            .backgroundColor(this.taskStatus === 'none' ? Color.Blue : this.taskStatus === 'retrieve' ? Color.Red : Color.Gray)
            .enabled(this.taskStatus === 'none' || this.taskStatus === 'retrieve')
            .onClick(() => {
              if (this.taskStatus === 'retrieve') {
                this.taskStatus = 'none'
                if (!this.isLoading && this.permissionGranted) {
                    this.message = '选择你的任务'
                    this.stopRecording()
                  }
              } else {
                this.taskStatus = 'retrieve'
                this.message = '找物助手工作中'
                this.startRecording()
              }
            })

          // coach启动按钮
          Button(this.taskStatus === 'coach'? '停止训练' : '开始训练')
            .width(150)
            .height(50)
            .backgroundColor(this.taskStatus === 'none' ? Color.Blue : this.taskStatus === 'coach' ? Color.Red : Color.Gray)
            .enabled(this.taskStatus === 'none' || this.taskStatus === 'coach')
            .onClick(() => {
              if (this.taskStatus === 'coach') {
                this.taskStatus = 'none'
                this.message = '选择你的任务'
                this.stopRecording()
              } else {
                this.taskStatus = 'coach'
                this.message = 'ai教练工作中'
                this.videoStream()
                this.startRecording()
              }
            })
        }
        .width('100%')  // 设置Row占满全宽
        .justifyContent(FlexAlign.SpaceBetween)  // 两端对齐
        .padding(20)
        .margin({ top: 15 })

        // 打牌启动按钮
        Button(this.taskStatus === 'poker'? '结束打牌' : '开始打牌')
          .width(150)
          .height(50)
          .backgroundColor(this.taskStatus === 'none' ? Color.Blue : this.taskStatus === 'poker' ? Color.Red : Color.Gray)
          .enabled(this.taskStatus === 'none' || this.taskStatus === 'poker')
          .onClick(() => {
            if (this.taskStatus === 'poker') {
              this.taskStatus = 'none'
              this.message = '选择你的任务'
              this.stopRecording()
            } else {
              this.taskStatus = 'poker'
              this.message = 'ai教练工作中'
              this.videoStream()
              this.startRecording()
            }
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