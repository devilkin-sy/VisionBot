import camera from '@ohos.multimedia.camera';
import hilog from '@ohos.hilog';

interface CamDev {
  name: string,
  val: number
}

const TAG: string = 'multiCam';
const DOMAIN: number = 0xFF00;

@CustomDialog
@Component
export default struct MultiCameraDialog {
  private controller: CustomDialogController
  @Consume('cameraManager') cameraManager: camera.CameraManager
  @Link selectedCamera: number
  @State cameraDev: Array<camera.CameraDevice> = []
  @State cameraList: Array<CamDev> = []
  private CAMERA_TYPE: camera.CameraType[] = [
  camera.CameraType.CAMERA_TYPE_DEFAULT,
  camera.CameraType.CAMERA_TYPE_WIDE_ANGLE,
  camera.CameraType.CAMERA_TYPE_ULTRA_WIDE,
  camera.CameraType.CAMERA_TYPE_TELEPHOTO,
  camera.CameraType.CAMERA_TYPE_TRUE_DEPTH
]

  aboutToAppear() {
    this.cameraDev = this.cameraManager.getSupportedCameras()
    this.cameraDev.forEach((item: camera.CameraDevice, index: number) => {
      if (item.connectionType == camera.ConnectionType.CAMERA_CONNECTION_BUILT_IN && item.cameraPosition == camera.CameraPosition.CAMERA_POSITION_FRONT) {
        this.cameraList.push({ name: '本端(前置)', val: index })
      }
      if (item.connectionType == camera.ConnectionType.CAMERA_CONNECTION_BUILT_IN && item.cameraPosition == camera.CameraPosition.CAMERA_POSITION_BACK) {
        this.cameraList.push({ name: '本端(后置)', val: index })
      }
    })
    try {
      const remoteCams = this.cameraManager.getCameraDevices(camera.CameraPosition.CAMERA_POSITION_BACK, this.CAMERA_TYPE,
        camera.ConnectionType.CAMERA_CONNECTION_REMOTE)
      if (remoteCams) {
        hilog.info(DOMAIN, TAG, `找到远端设备${remoteCams[0].cameraId}`)
        this.cameraList.push({ name: `远端(后置)`, val: -1 })
      }
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '未找到远端连接设备')
    }
    hilog.info(DOMAIN, TAG, '相机列表初始化完成')
  }

  aboutToDisappear(): void {
    this.cameraDev = []
    this.cameraList = []
    hilog.info(DOMAIN, TAG, `退出选择摄像头界面`)
  }

  build() {
    Column() {
      Row() {
        Text('选择摄像头')
          .fontSize(20)
          .fontWeight(500)
          .fontColor('#182431')
        LoadingProgress()
          .color(Color.Gray)
          .size({ width: 20, height: 20 })
      }
      .margin({ top: 10 })
      .width('96%')
      .justifyContent(FlexAlign.SpaceBetween)

      Column() {
        Text('检测到设备')
          .fontSize(14)
          .fontWeight(500)
          .opacity(0.5)
          .fontFamily('HarmonyHeiTi')
          .fontColor('#182431')
          .textAlign(TextAlign.Start)
          .width('100%')
          .margin({ bottom: 10 })
        ForEach(this.cameraList, (item: CamDev) => {
          Row() {
            Text(item.name)
              .fontSize(18)
              .fontWeight(500)
              .fontColor('#182431')
              .width('60%')
            Radio({ value: 'Radio1', group: 'radioGroup' }).checked(false)
              .size({ width: 20, height: 20 })
              .onChange((isChecked: boolean) => {
                // 改变摄像头选择并更新摄像头画面
                this.selectedCamera = item.val
                this.controller.close()
              })
          }
          .justifyContent(FlexAlign.SpaceBetween)
          .width('100%')

          Divider().width('86%').margin({ left: 40 })
        })
      }
      .margin( { top: 24 })
      .width('96%')
    }
    .justifyContent(FlexAlign.SpaceAround)
    .width(336)
    .padding('2%')
    .borderRadius(32)
    .backgroundColor('#FFFFFF')
  }
}