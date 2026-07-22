import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import common from '@ohos.app.ability.common';
import hilog from '@ohos.hilog';
import camera from '@ohos.multimedia.camera';

import { AudioDeviceManager } from '../tools/audioDeviceManager'
import { TTSManager } from '../tools/ttsManager'
import { cameraServiceManager } from '../tools/cameraManager'
import { AudioService } from '../tools/audioService'
import MultiCameraPage from './MultiCameraPage'

const TAG: string = 'MainPage';
const DOMAIN: number = 0xFF00;

@Entry
@Component
struct Index {
  @State message: string = 'VisionBot';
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

  private myController: XComponentController = new XComponentController();
  private inTask: boolean = false
  private multiCameraPageController: CustomDialogController = new CustomDialogController({
    builder: MultiCameraPage({ selectedCamera: $selectedCamera }),
    autoCancel: false,
    customStyle: true
  })
  @Provide cameraManager: camera.CameraManager | null = null;

  async aboutToAppear() {
    await this.initPermissions()
    this.cameraManager = await this.CameraServiceManager.initCamera()
    TTSManager.initTtsEngine()
    AudioService.initAudioService()
  }

  async aboutToDisappear() {
    await this.CameraServiceManager.releaseCamera();
    TTSManager.clearTTS()
    AudioService.releaseAudioService()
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

  private onCameraChanged() {
    hilog.info(DOMAIN, TAG, `当前选择摄像头：${this.selectedCamera}`)
    this.CameraServiceManager.cameraPreview(this.selectedCamera)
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

        Stack() {
          Text(AudioService.resultText)
            .fontSize(12)
            .textAlign(TextAlign.Center)
            .width('100%')
        }
        .border({ width: 2, color: Color.Black, radius: 10, style: BorderStyle.Solid})
      }
      .translate({ y: -30 })
      .width('100%')
      .height('100%')
      .padding(20)
      .backgroundColor(Color.White)

      Button(this.taskStatus === 'retrieve' ? '停止找物' : '开始找物')
        .width('80%')
        .height(50)
        .position({ x: '50%', y: '93%' })  // 使用百分比定位
        .translate({ x: '-50%', y: 0 })    // 水平居中
        .backgroundColor(this.taskStatus === 'none' ? Color.Blue : Color.Red)
        .onClick(() => {
          if (this.taskStatus === 'none') {
            this.taskStatus = 'vision'
            this.CameraServiceManager.videoStream(1000)
            AudioService.setInputProcess(1000)
            AudioService.startRecording()
          } else {
            this.taskStatus = 'none'
            AudioService.stopRecording()
            this.CameraServiceManager.clearVideoStream()
            AudioService.clearInputProcess()
          }
        })
    }
  }
}