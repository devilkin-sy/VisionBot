import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN = 0x0000;

@Entry
@Component
struct FloatWindow {
  @State title: string = 'Phone-Runtime';
  @State message: string = '后台服务中...';
  @State isClicked: boolean = false;

  build() {
    Flex({
      direction: FlexDirection.Column,
      alignItems: ItemAlign.Center,
      justifyContent: FlexAlign.Center
    }) {
      Text(this.title)
        .fontSize(8)
        .fontWeight(FontWeight.Bold)
        .fontColor('#000000')
      Text(this.message)
        .fontSize(8)
        .fontColor('#666666')
        .margin({ top: 5 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#4dffffff')
    .borderRadius(10)
    .shadow({
      radius: 5,
      color: '#808080',
      offsetX: 2,
      offsetY: 2
    })
    .onClick(() => {
      // 响应点击事件
      this.isClicked = !this.isClicked;
      if (this.isClicked) {
        this.message = '浮窗点击未设置事件';
      } else {
        this.message = '后台服务中...';
      }
      hilog.info(DOMAIN, 'FloatWindow', `浮窗被点击，当前状态: ${this.message}`);
    })
  }
}