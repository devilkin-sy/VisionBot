import hilog from '@ohos.hilog';
import common from '@ohos.app.ability.common';
import camera from '@ohos.multimedia.camera';
import image from '@ohos.multimedia.image';
import { util } from '@kit.ArkTS'

import { ImageContent } from '../openaiFeature/ChatMessage'

const TAG: string = 'cameraManager';
const DOMAIN: number = 0xFF00;

export interface ICameraGetter {
  getInTask: () => boolean;
  getTaskStatus: () => string;
  setInTask: (taskStatus: boolean) => void;
  setMsg: (msg: string) => void
}

const CAMERA_TYPE: camera.CameraType[] = [
  camera.CameraType.CAMERA_TYPE_DEFAULT,
  camera.CameraType.CAMERA_TYPE_WIDE_ANGLE,
  camera.CameraType.CAMERA_TYPE_ULTRA_WIDE,
  camera.CameraType.CAMERA_TYPE_TELEPHOTO,
  camera.CameraType.CAMERA_TYPE_TRUE_DEPTH
]

export interface imgPack {
  img: ImageContent,
  time: number
}

export interface resolution {
  width: number,
  height: number
}

@Observed
export class cameraServiceManager {
  surfaceId: string = '';

  private currentImg: ImageContent = {
    url: '',
    mime: 'image/jpg'
  }
  private curTime: number = Date.now()
  private videoId: number | null = null;
  private cameraManager: camera.CameraManager | null = null;
  private cameraInput: camera.CameraInput | null = null;
  private photoOutput: camera.PhotoOutput | null = null;
  private previewOutput: camera.PreviewOutput | null = null;
  private session: camera.PhotoSession | undefined = undefined;
  private cameraGetter: ICameraGetter
  private base64Helper = new util.Base64Helper()
  private targetResolution: resolution = { width: 640, height: 480 }

  constructor(stateGetter: ICameraGetter) {
    this.cameraGetter = stateGetter;
  }

  // 初始化相机
  async initCamera() {
    const context = getContext(this) as common.UIAbilityContext;
    this.cameraManager = await camera.getCameraManager(context)
    hilog.info(DOMAIN, TAG, `相机服务初始化成功`);
    return this.cameraManager
  }

  async cameraPreview(selectDev?: number) {
    await this.releaseCamera();
    if (!this.cameraManager) {
      hilog.warn(DOMAIN, TAG, `相机服务尚未初始化`);
      return;
    }

    try {
      const cameras = this.cameraManager.getSupportedCameras();
      hilog.info(DOMAIN, TAG, `可用摄像机数量: ${cameras.length}`);

      let cameraDevice = cameras[0]
      if (selectDev === -1) {
        const chosenCams = this.cameraManager.getCameraDevices(camera.CameraPosition.CAMERA_POSITION_BACK, CAMERA_TYPE,
          camera.ConnectionType.CAMERA_CONNECTION_REMOTE)
        cameraDevice = chosenCams[0]
      }
      if (selectDev && selectDev > 0) {
        cameraDevice = cameras[selectDev]
      }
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
        return profile.size.height === this.targetResolution.height && profile.size.width === this.targetResolution.width;
      }) || outputCapability.previewProfiles[0];
      let targetPhotoProfile = outputCapability.photoProfiles.find((profile) => {
        return profile.size.height === this.targetResolution.height && profile.size.width === this.targetResolution.width;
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
        // hilog.info(DOMAIN, TAG, '获取图片中');
        if (errCode || component === undefined) {
          hilog.error(DOMAIN, TAG, `获取图片失败: ${errCode}`);
        }
        let buffer: ArrayBuffer;
        if (component.byteBuffer) {
          buffer = component.byteBuffer
          // 先转为pixelmap以进行压缩
          const imageSource: image.ImageSource = image.createImageSource(buffer);
          imageSource.createPixelMap({
            desiredPixelFormat: image.PixelMapFormat.BGRA_8888,
            desiredSize: {
              width: this.targetResolution.width,
              height: this.targetResolution.height
            },
            rotate: 0
          }).then(async (pm) => {
            const imagePacker = image.createImagePacker(); // 创建编码器
            const packOpts: image.PackingOption = {
              format: 'image/jpeg', // 指定JPG格式
              quality: 85,          // 压缩质量（1-100）
              desiredDynamicRange: image.PackingDynamicRange.AUTO // HDR自适应
            };
            // 压缩
            const jpgData: ArrayBuffer = await imagePacker.packToData(pm, packOpts);
            // 转为base64
            const compressedUint8Array = new Uint8Array(jpgData)
            const base64Img = await this.base64Helper.encodeToStringSync(compressedUint8Array)
            this.currentImg.url = base64Img
            this.curTime = Date.now()
            hilog.info(DOMAIN, TAG, `当前帧base64长度${base64Img.length}`)
            pm.release()
          }).finally(() => {
            imageSource.release()
            imageObj.release()
          })
          // 直接转为base64编码
          // const uint8Array = new Uint8Array(buffer)
          // let base64Img = this.base64Helper.encodeToStringSync(uint8Array)
          // hilog.info(DOMAIN, TAG, `当前帧base64长度${base64Img.length}`)
          // this.currentImg.url = base64Img
          // this.curTime = Date.now()
          // 释放image资源
          // imageObj.release()
          // hilog.info(DOMAIN, TAG, '图片获取完成')
        } else {
          imageObj.release()
          hilog.error(DOMAIN, TAG, 'Buffer为空');
        }
      });
    });
  }

  getCurrentImg(): imgPack {
    hilog.info(DOMAIN, TAG, '获取图片调用')
    let ImgPack: imgPack = {
      img: this.currentImg,
      time: this.curTime
    }
    return ImgPack
  }

  async takePhoto() {
    try {
      let photoSettings: camera.PhotoCaptureSetting = {
        quality: camera.QualityLevel.QUALITY_LEVEL_LOW,
        rotation: camera.ImageRotation.ROTATION_0,
      };

      if (!this.photoOutput) {
        hilog.error(DOMAIN, TAG, `照片输出接口未定义`);
      }
      else {
        await this.photoOutput.capture(photoSettings);
      }
      this.cameraGetter.setMsg('找寻中');

    } catch (error) {
      this.cameraGetter.setMsg('拍照失败');
      hilog.error(DOMAIN, TAG, `拍照失败: ${error.message}`);
    }
  }

  videoStream(loopTime: number) {
    try {
      let photoSettings: camera.PhotoCaptureSetting = {
        quality: camera.QualityLevel.QUALITY_LEVEL_LOW,
        rotation: camera.ImageRotation.ROTATION_0,
      };

      if (!this.photoOutput) {
        hilog.error(DOMAIN, TAG, `照片输出接口未定义`);
      }
      else {
        this.videoId = setInterval(() => {
          this.photoOutput?.capture(photoSettings);
        }, loopTime) // 拍照间隔（ms）
        hilog.info(DOMAIN, TAG, `开始拍照循环: ${this.videoId}`)
      }
    } catch (error) {
      this.cameraGetter.setMsg('拍照失败');
      hilog.error(DOMAIN, TAG, `拍照失败: ${error.message}`);
    }
  }

  clearVideoStream() {
    if (this.videoId != null) {
      hilog.info(DOMAIN, TAG, '触发拍照循环清除')
      clearInterval(this.videoId)
      this.videoId = null
    }
  }

  async releaseCamera() {
    try {
      // if (this.session) {
      //   await this.session.stop()
      // }
      if (this.cameraInput) {
        await this.cameraInput.close()
        this.cameraInput = null
      }
      if (this.previewOutput) {
        await this.previewOutput.stop();
        await this.previewOutput.release()
        this.previewOutput = null
      }
      if (this.photoOutput) {
        await this.photoOutput.release()
        this.photoOutput = null
      }
      if (this.session) {
        await this.session.stop()
        await this.session.release()
        this.session = undefined
      }
      hilog.info(DOMAIN, TAG, `releaseCamera success`)
    } catch (err) {
      hilog.error(DOMAIN, TAG, `releaseCamera fail err: ${err.message}, ${err.code}`)
    }
  }
}