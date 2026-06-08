import hilog from '@ohos.hilog';
import audio from '@ohos.multimedia.audio';

import { AudioDeviceManager } from '../tools/audioManager'

const TAG: string = 'ChannelAudioTest';
const DOMAIN: number = 0xFF00;

interface audioDev {
  name: string,
  val: number
}

interface selectDevCha {
  type: string,
  name: string
}

@CustomDialog
@Component
export default struct AudioChannelDialog {
  private controller: CustomDialogController
  private deviceList: audio.AudioDeviceDescriptors = []
  private audioList: Array<audioDev> = []

  async aboutToAppear() {
    await AudioDeviceManager.refreshDevices()
    this.deviceList = AudioDeviceManager.getDeviceList()
    this.deviceList.forEach((item: audio.AudioDeviceDescriptor, index: number) => {
      this.audioList.push({ name: item.displayName, val: index })
    })
    hilog.info(DOMAIN, TAG, '相机列表初始化完成')
  }

  build() {
    Column() {
      Row() {
        Text('选择音频设备')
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
        ForEach(this.audioList, (item: audioDev) => {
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
                AudioDeviceManager.selectInputDevice(this.deviceList[item.val])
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