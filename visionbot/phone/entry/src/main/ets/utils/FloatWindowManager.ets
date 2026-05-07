import { UIAbility } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';

const DOMAIN = 0x0000;

class FloatWindowManager {
  private floatWindow: window.Window | null = null;
  private isFloatWindowShown: boolean = false;

  // 创建并显示浮窗
  async showFloatWindow(ability: UIAbility): Promise<void> {
    try {
      if (this.isFloatWindowShown) {
        return;
      }

      // 创建全局浮窗
      const config: window.Configuration = {
        name: 'globalFloatWindow',
        windowType: window.WindowType.TYPE_FLOAT,
        ctx: ability.context
      };

      this.floatWindow = await window.createWindow(config);
      
      // 设置浮窗内容
      await this.floatWindow.setUIContent('pages/FloatWindow');
      
      // 设置浮窗位置和大小
      await this.floatWindow.resize(380, 100);
      await this.floatWindow.moveWindowTo(900, 2730);
      
      // 设置浮窗为可触摸
      await this.floatWindow.setWindowTouchable(true);
      
      // 显示浮窗
      await this.floatWindow.showWindow();
      
      this.isFloatWindowShown = true;
      hilog.info(DOMAIN, 'FloatWindowManager', '浮窗显示成功');
    } catch (err) {
      hilog.error(DOMAIN, 'FloatWindowManager', '显示浮窗失败: %{public}s', JSON.stringify(err));
    }
  }

  // 隐藏浮窗
  async hideFloatWindow(): Promise<void> {
    try {
      if (!this.isFloatWindowShown || !this.floatWindow) {
        return;
      }

      // 隐藏并销毁浮窗
      await this.floatWindow.destroyWindow();
      
      this.floatWindow = null;
      this.isFloatWindowShown = false;
      hilog.info(DOMAIN, 'FloatWindowManager', '浮窗隐藏成功');
    } catch (err) {
      hilog.error(DOMAIN, 'FloatWindowManager', '隐藏浮窗失败: %{public}s', JSON.stringify(err));
    }
  }
}

export default new FloatWindowManager();