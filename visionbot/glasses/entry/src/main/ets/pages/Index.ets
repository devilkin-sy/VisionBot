import handtracking from 'libhandtracking.so';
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
import textToSpeech from '@hms.ai.textToSpeech'
import WearEngine from '@kit.WearEngine';

import { audioDeviceManager } from '../tools/audioManager'
import { ModelFileManager } from '../tools/modelFileManager'
import { DEFAULT } from '@ohos/hypium';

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
  @State processedImage: string = '';
  @State resPixelMap: PixelMap | null = null;
  @State isLoading: boolean = false;
  @State permissionGranted: boolean = false;
  @State isListening: boolean = false;
  @State isRecording: boolean = false;
  @State inputText: string = '';
  @State replyMsg: string = '' // message_out内容
  @State isCameraMuted: boolean = false

  private surfaceId: string = '';
  private timerId: number | null = null;
  private cameraManager: camera.CameraManager | null = null;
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
  private replyFile: string = `${this.context.filesDir}/out/message_out.json`
  private ttsEngine: textToSpeech.TextToSpeechEngine | undefined = undefined
  private inTask: boolean = false
  private curId: number = Date.now()

  /*
   初始化相关配置
   */
  async aboutToAppear() {
    await this.initPermissions();
    // 初始化模型
    ModelFileManager.initModelFile();
    this.initHandTracking();
    // 初始化相机服务
    await this.initCamera();
    this.initEngine();
    this.initTtsEngine()
    // 设置音频输出设备，优先眼镜
    await audioDeviceManager.refreshDevices()
    const deviceList = audioDeviceManager.getDeviceList()
    // 找一下deviceList里面眼镜设备对应的displayname，到下面做查找
    const targetDevice = deviceList.find(device => device.displayName === 'ai glass')
    if (targetDevice) {
      audioDeviceManager.selectInputDevice(targetDevice)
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

  // 初始化手部追踪模型
  initHandTracking(): void {
    try {
      if (!this.permissionGranted) {
        this.message = '请先授予文件访问权限';
        return;
      }

      hilog.info(DOMAIN, TAG, '开始初始化手部追踪模型...');
      this.message = '正在初始化模型...';

      const context = getContext(this) as common.UIAbilityContext;

      const modelDir: string = context.filesDir;
      hilog.info(DOMAIN, TAG, `sandbox dir: ${modelDir}`)
      const anchorsPath: string = modelDir+'/anchors.csv';
      const palmDetectionPath: string = modelDir+'/palm_detection_lite.onnx';
      const handLandmarkPath: string = modelDir+'/hand_landmark_lite.onnx';

      // 初始化模型
      const result: number = handtracking.Init(
        anchorsPath,
        palmDetectionPath,
        handLandmarkPath
      );

      if (result === 0) {
        this.message = '模型初始化成功！';
        hilog.info(DOMAIN, TAG, '手部追踪模型初始化成功');
      } else {
        this.message = '模型初始化失败！';
        hilog.error(DOMAIN, TAG, `手部追踪模型初始化失败,错误码: ${result}`);
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `初始化过程中发生错误: ${error}`);
      this.message = '初始化错误: ' + (error as Error).message;
    }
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

  // 初始化tts引擎
  private async initTtsEngine() {
    const initParams: textToSpeech.CreateEngineParams = {
      language: 'zh-CN',
      person: 0, // 默认女声
      online: 1   // 离线模式
    };

    return new Promise<void>((resolve, reject) => {
      textToSpeech.createEngine(initParams, (err: BusinessError, engine) => {
        if (err) {
          hilog.error(DOMAIN, TAG, `TTS引擎创建失败: ${err.code}`);
          reject(err);
          return;
        }
        this.ttsEngine = engine;
        hilog.info(DOMAIN, TAG, 'TTS引擎初始化成功');
        resolve();
      });
    });
  }

  // 设置asr回调
  private setListener() {
    if (!this.asrEngine) return

    let listener: speechRecognizer.RecognitionListener = {
      onStart: (sessionId: string, eventMessage: string) => {
        hilog.info(DOMAIN, TAG2, `识别开始: ${sessionId}`)
      },
      onEvent: (sessionId: string, eventCode: number, eventMessage: string) => {
        hilog.info(DOMAIN, TAG2, `事件: ${eventCode} - ${eventMessage}`)
      },
      onResult: (sessionId: string, result: speechRecognizer.SpeechRecognitionResult) => {
        hilog.info(DOMAIN, TAG2, `识别结果: ${JSON.stringify(result)}`)
        if (result.result && result.result.trim() !== '') {
          // 修改为后续输入
          this.inputText = result.result
        }
      },
      onComplete: (sessionId: string, eventMessage: string) => {
        hilog.info(DOMAIN, TAG2, `识别完成: ${eventMessage}`)
        if (this.audioCapturer) {
          this.audioCapturer.stop()
        }
        // 触发关键词检测
        if (this.inputText) {
          // 先删除之前的message_out
          if (hasFile(this.replyFile)) {
            fs.unlinkSync(this.replyFile)
          }
          this.takePhoto()
          // 等待结果返回
          this.timerId = setInterval(() => {
            if (hasFile(this.replyFile)) {
              const ReplyFileRaw = fs.readTextSync(this.replyFile)
              const ReplyData: ReplyFormat[] = JSON.parse(ReplyFileRaw)
              // 检查是否是有效的消息格式
              if (!ReplyData || !Array.isArray(ReplyData)) {
                console.error('Message_out.json读取失败')
              }
              // ReplyData目前设计为只有一条消息
              const ReplyItem = ReplyData[0]
              this.replyMsg = ReplyItem.content
              this.speakChunk(this.replyMsg, Date.now().toString() + '_' + Math.random().toString(36).substr(2, 9))
              fs.unlinkSync(this.replyFile)
              // 尝试跳出轮询
              clearInterval(this.timerId);
              this.timerId = null;
              this.inTask = false
              // if (this.audioCapturer) {
              //   this.audioCapturer.start()
              //   hilog.info(DOMAIN, TAG2, '录音重启')
              // }
            } else {
              // 继续拍照
              this.takePhoto()
            }
          }, 3000); // 轮询间隔3s
        }
      },
      onError: (sessionId: string, errorCode: number, errorMessage: string) => {
        hilog.error(DOMAIN, TAG2, `识别错误: ${errorCode} - ${errorMessage}`)
        this.isRecording = false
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
      let audioParam: speechRecognizer.AudioInfo = {
        audioType: 'pcm',
        sampleRate: 16000,
        soundChannel: 1,
        sampleBit: 16
      }

      let recognizerParams: speechRecognizer.StartParams = {
        sessionId: this.sessionId,
        audioInfo: audioParam
      };

      hilog.info(DOMAIN, TAG2, '录音启动')
      this.asrEngine.startListening(recognizerParams);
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
          // 将音频数据写入识别引擎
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
  // async processImage(): Promise<void> {
  // async processImage(pixelMap: image.PixelMap, inputWidth: number, inputHeight: number): Promise<image.PixelMap> {
  async processImage(pixelMap: image.PixelMap, inputWidth: number, inputHeight: number): Promise<void> {
    if (this.isLoading || !this.permissionGranted) {
      hilog.warn(DOMAIN, TAG, '图像处理前置未完成')
    }

    this.isLoading = true;
    this.message = '正在处理图片...';

    try {
      // 获取图像的实际尺寸（可能因为 desiredSize 而改变）
      const actualInfo = await pixelMap.getImageInfo();
      const width = actualInfo.size.width;
      const height = actualInfo.size.height;

      const buffer: ArrayBuffer = new ArrayBuffer(pixelMap.getPixelBytesNumber());
      await pixelMap.readPixelsToBuffer(buffer);
      const rgbaData = new Uint8Array(buffer);

      let imageData: Uint8Array;
      const totalPixels = width * height;
      imageData = new Uint8Array(totalPixels * 3);

      for (let i = 0; i < totalPixels; i++) {
        const rgbaIndex = i * 4;
        const rgbIndex = i * 3;

        imageData[rgbIndex] = rgbaData[rgbaIndex];      // R
        imageData[rgbIndex + 1] = rgbaData[rgbaIndex + 1]; // G
        imageData[rgbIndex + 2] = rgbaData[rgbaIndex + 2]; // B
        // 跳过Alpha通道
      }

      pixelMap.release();

      // 调用C++库处理图片
      const resultData: Uint8Array = handtracking.ProcessImage(
        imageData,
        inputWidth,
        inputHeight,
        3  // RGB channels
      );
      hilog.info(DOMAIN, TAG, `处理结果数据大小: ${resultData.byteLength}`)

      // 判断结果是否有截图
      let isCut: boolean = false
      let resPixelMap: PixelMap
      if (resultData.length === inputWidth*inputHeight*3) {
        resPixelMap = await this.convertRGBtoRGBA(resultData, inputWidth, inputHeight)
      } else {
        isCut = true
        let crop_size: number = Math.floor(Math.min(inputWidth, inputHeight) * 0.25)
        resPixelMap = await this.convertRGBtoRGBA(resultData, crop_size, crop_size)
      }

      this.processedImage = 'have result';
      this.resPixelMap = resPixelMap;

      const imgName = await this.savePixelMapAsJpg(this.resPixelMap)
      if (this.inTask) {
        await this.saveMessageOut('', imgName)
      } else {
        await this.saveMessageOut(this.inputText, imgName)
        this.inTask = true
      }

      this.message = '指尖检测完成';

    } catch (error) {
      this.message = '处理失败: ' + (error as Error).message;
    } finally {
      this.isLoading = false;
    }
  }

  async convertRGBtoRGBA(rgbData: Uint8Array, targetWidth: number, targetHeight: number): Promise<image.PixelMap> {
    // 创建 RGBA 数据：RGB + Alpha 通道
    const rgbaData = new Uint8Array(targetWidth * targetHeight * 4);

    for (let i = 0, j = 0; i < rgbData.length; i += 3, j += 4) {
      rgbaData[j] = rgbData[i];       // R
      rgbaData[j + 1] = rgbData[i + 1]; // G
      rgbaData[j + 2] = rgbData[i + 2]; // B
      rgbaData[j + 3] = 255;           // A (完全不透明)
    }

    const imageSourceOptions: image.InitializationOptions = {
      alphaType: image.AlphaType.UNPREMUL,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true,
      scaleMode: image.ScaleMode.FIT_TARGET_SIZE,
      size: { width: targetWidth, height: targetHeight }
    };

    return await image.createPixelMap(rgbaData.buffer, imageSourceOptions);
  }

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

  async cameraPreview() {
    await this.releaseCamera();
    if (!this.cameraManager) {
      hilog.warn(DOMAIN, TAG, `相机服务尚未初始化`);
      return;
    }

    try {
      this.cameraManager.on('cameraStatus', (err, cameraStatusInfo) => {})
      const cameras = this.cameraManager.getSupportedCameras();
      // const cameraDevice = this.cameraManager.getCameraDevice(camera.CameraPosition.CAMERA_POSITION_UNSPECIFIED, camera.CameraType.CAMERA_TYPE_DEFAULT, camera.ConnectionType.CAMERA_CONNECTION_REMOTE)
      hilog.info(DOMAIN, TAG, `可用摄像机数量: ${cameras.length}`);

      const cameraDevice = cameras.find(Cam => Cam.connectionType === camera.ConnectionType.CAMERA_CONNECTION_REMOTE) ||
        cameras[0]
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

      // this.setPreviewOutputCb(this.previewOutput);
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
  }

  setPhotoOutputCb(photoOutput: camera.PhotoOutput) {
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
          }).then((pm) => {
            this.processImage(pm, imageInfo.size.width, imageInfo.size.height);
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
      this.message = '拍照成功';

    } catch (error) {
      this.message = '拍照失败';
      hilog.error(DOMAIN, TAG, `拍照失败: ${error}`);
    }
  }


  /*
   跨app/设备间通信
   */
  async savePixelMapAsJpg(pixelMap: image.PixelMap): Promise<string> {
    const imagePacker = image.createImagePacker(); // 创建编码器
    const packOpts: image.PackingOption = {
      format: 'image/png', // 指定JPG格式
      quality: 75,          // 压缩质量（1-100）
      desiredDynamicRange: image.PackingDynamicRange.AUTO // HDR自适应
    };
    const fileName = `res_img_${Date.now()}.png`
    const filePath = `${this.context.filesDir}/assets/${fileName}`
    try {
      if (hasFile(filePath)) {
        fs.unlinkSync(filePath)
      }
      hilog.info(DOMAIN, TAG2, '原文件已删除');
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

  async saveMessageOut(chatMessage: string, imgName: string) {
    try {
      const task: string = this.inputText.includes('找')? 'retrieve' : 'identify'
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

      if (imgName) {
        const imgInfo: ImageInfo = {
          path: imgName,
          mime: 'image/jpeg'
        }
        msg2save.images = [imgInfo]
      }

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
   tts流程
   */
  private speakChunk(text: string, id: string) {
    if (!this.ttsEngine || !text || text.trim().length === 0) {
      return;
    }

    let speakListener: textToSpeech.SpeakListener = {
      // 开始播报回调
      onStart(requestId: string, response: textToSpeech.StartResponse) {
        hilog.info(DOMAIN, TAG, `onStart, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 合成完成及播报完成回调
      onComplete(requestId: string, response: textToSpeech.CompleteResponse) {
        hilog.info(DOMAIN, TAG, `onComplete, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 停止播报回调
      onStop(requestId: string, response: textToSpeech.StopResponse) {
        hilog.info(DOMAIN, TAG, `onStop, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 返回音频流
      onData(requestId: string, audio: ArrayBuffer, response: textToSpeech.SynthesisResponse) {
        hilog.info(DOMAIN, TAG, `onData, requestId: ${requestId} sequence: ${JSON.stringify(response)} audio: ${JSON.stringify(audio)}`);
      },
      // 错误回调
      onError(requestId: string, errorCode: number, errorMessage: string) {
        hilog.error(DOMAIN, TAG, `onError, requestId: ${requestId} errorCode: ${errorCode} errorMessage: ${errorMessage}`);
      }
    }
    // 设置回调
    this.ttsEngine.setListener(speakListener)
    // 设置播报相关参数
    let extraParam: Record<string, Object> = {"queueMode": 0, "speed": 1, "volume": 1, "pitch": 1, "languageContext": 'zh-CN',
      "audioType": "pcm", "soundChannel": 1, "playType": 1 }
    let speakParams: textToSpeech.SpeakParams = {
      requestId: id, // requestId在同一实例内仅能用一次，请勿重复设置
      extraParams: extraParam
    }

    try {
      this.ttsEngine.speak(text, speakParams);
    } catch (err) {
      console.error(`error code: ${err.code}, message: ${err.message}.`)
    }
  }

  /*
   页面相关内容
   */
  async onPageHide() {
    await this.releaseCamera()
    this.isCameraMuted = true
  }

  onPageShow(): void {
    if (this.isCameraMuted) {
      this.cameraPreview()
      this.isCameraMuted = false
    }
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
    if (this.ttsEngine) {
      this.ttsEngine.shutdown()
      this.ttsEngine = undefined
    }
    this.clearFolder(`${this.context.filesDir}/assets`)
    this.clearFolder(`${this.context.filesDir}/in`)
  }

  build(): void {
    Column({ space: -10 }) {
      // 显示当前状态信息
      Text(this.message)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .textAlign(TextAlign.Center)
        .width('100%')
        .margin({ top: 50 })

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
          // .renderFit(RenderFit.RESIZE_CONTAIN)
          .width(300)
          .height(250)
          .backgroundColor(Color.Black)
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

      // 显示处理后的图片
      if (this.processedImage) {
        Image(this.resPixelMap)
          .width(300)
          .height(200)
          .objectFit(ImageFit.Contain)
          .border({ width: 1, color: Color.Green })
          .margin({ top: 10 })
      } else {
        Column() {
          Text('处理后图片将显示在这里')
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

      // 权限提示
      if (!this.permissionGranted) {
        Text('需要文件访问权限才能运行指尖检测')
          .fontSize(14)
          .fontColor(Color.Red)
          .textAlign(TextAlign.Center)
          .width('100%')
          .margin({ top: 10 })
      }
      // 显示状态信息
      // if (this.isLoading) {
      //   LoadingProgress()
      //     .color(Color.Blue)
      //     .width(50)
      //     .height(50)
      //     .margin({ top: 20 })
      // }

      // 启动按钮
      Button(this.isListening ? '监听中...' : '开始监听')
        .width(200)
        .height(50)
        // .backgroundColor(this.isLoading || !this.permissionGranted ? Color.Gray : Color.Blue)
        .backgroundColor(Color.Blue)
        // .enabled(!this.isLoading && this.permissionGranted)
        .onClick(() => {
          if (!this.isLoading && this.permissionGranted) {
            if (this.isListening) {
              this.isListening = false
              this.message = '点击重新开始聆听'
              this.stopRecording()
              // if (this.intervalId != null) {
              //   clearInterval(this.intervalId)
              //   this.intervalId = null
              // }
            } else {
              this.isListening = true
              this.message = '聆听中'
              this.startRecording()
              // if (!this.intervalId) {
              //   this.intervalId = setInterval(() => {
              //     this.takePhoto();
              //   }, 2000)
              //   hilog.info(DOMAIN, TAG2, `创建循环id: ${this.intervalId}`)
              // }
            }
          }
        })
        .margin({ top: 15 })
    }
    .translate({y: -40})
    .width('100%')
    .height('100%')
    .padding(20)
    .backgroundColor(Color.White)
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