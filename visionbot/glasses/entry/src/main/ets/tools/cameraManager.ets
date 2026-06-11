import hilog from '@ohos.hilog';
import common from '@ohos.app.ability.common';
import camera from '@ohos.multimedia.camera';
import image from '@ohos.multimedia.image';

import { transFileManager } from './transFileManager'

const TAG: string = 'cameraManager';
const DOMAIN: number = 0xFF00;
const timeGap = 500
const imgNum = 10

export interface ICameraGetter {
  getInTask: () => boolean;
  getMessageManager: () => transFileManager;
  getTaskStatus: () => string;
  getInputText: () => string;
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

@Observed
export class cameraServiceManager {
  resPixelMap: PixelMap | null = null;
  surfaceId: string = '';

  private videoId: number | null = null;
  private cameraManager: camera.CameraManager | null = null;
  private cameraInput: camera.CameraInput | null = null;
  private photoOutput: camera.PhotoOutput | null = null;
  private previewOutput: camera.PreviewOutput | null = null;
  private session: camera.PhotoSession | undefined = undefined;
  private imgList: string[] = []
  private cameraGetter: ICameraGetter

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
        return profile.size.height === 480 && profile.size.width === 640;
      }) || outputCapability.previewProfiles[0];
      let targetPhotoProfile = outputCapability.photoProfiles.find((profile) => {
        return profile.size.height === 480 && profile.size.width === 640;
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
            const imgName = await this.cameraGetter.getMessageManager().savePixelMapAsJpg(pm)
            if (this.cameraGetter.getTaskStatus() === 'retrieve') {
              if (this.cameraGetter.getInTask()) {
                await this.cameraGetter.getMessageManager().saveMessageOut('', [imgName], 'retrieve')
              } else {
                await this.cameraGetter.getMessageManager().saveMessageOut(this.cameraGetter.getInputText(), [imgName], 'retrieve')
                this.cameraGetter.setInTask(true)
              }
            } else if (this.cameraGetter.getTaskStatus() === 'coach') {
              // 健身教练每10s传一次图片
              this.imgList.push(imgName)
              if (this.imgList.length >= imgNum) {
                await this.cameraGetter.getMessageManager().saveMessageOut('', this.imgList, 'aicoach_imgs')
                this.imgList = []
              }
            } else if (this.cameraGetter.getTaskStatus()  === 'poker') {
              // 打牌助手每3s传一次图片
              this.imgList.push(imgName)
              if (this.imgList.length >= 6) {
                await this.cameraGetter.getMessageManager().saveMessageOut('', this.imgList, 'aicard_imgs')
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

  videoStream() {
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
          if (this.cameraGetter.getTaskStatus() === 'coach' || this.cameraGetter.getTaskStatus() === 'poker') {
            this.photoOutput?.capture(photoSettings);
          } else {
            // 跳出轮询
            clearInterval(this.videoId);
            this.videoId = null
          }
        }, timeGap); // 拍照间隔（ms）
      }

    } catch (error) {
      this.cameraGetter.setMsg('拍照失败');
      hilog.error(DOMAIN, TAG, `拍照失败: ${error.message}`);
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