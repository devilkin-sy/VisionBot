import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import floatWindowManager from '../utils/FloatWindowManager';

const DOMAIN = 0x0000;

// 创建全局计时器管理对象
export class TimerManager {
  private static instance: TimerManager;
  private timerId: number | null = null;
  private pollingInterval: number = 500; // 轮询间隔500ms
  private callbacks: Array<() => void> = [];

  // 获取单例实例
  public static getInstance(): TimerManager {
    if (!TimerManager.instance) {
      TimerManager.instance = new TimerManager();
    }
    return TimerManager.instance;
  }

  // 启动计时器
  public start(): void {
    if (this.timerId !== null) {
      return;
    }
    
    this.timerId = setInterval(() => {
      // 通知所有回调函数
      this.callbacks.forEach(callback => callback());
    }, this.pollingInterval);
    
    hilog.info(DOMAIN, 'TimerManager', 'Timer started with interval: %{public}d ms', this.pollingInterval);
  }

  // 停止计时器
  public stop(): void {
    if (this.timerId !== null) {
      clearInterval(this.timerId);
      this.timerId = null;
      hilog.info(DOMAIN, 'TimerManager', 'Timer stopped');
    }
  }

  // 设置轮询间隔
  public setPollingInterval(interval: number): void {
    this.pollingInterval = interval;
    // 如果计时器已经在运行，重启计时器以应用新的间隔
    if (this.timerId !== null) {
      this.stop();
      this.start();
    }
  }

  // 注册回调函数
  public registerCallback(callback: () => void): void {
    this.callbacks.push(callback);
    hilog.info(DOMAIN, 'TimerManager', 'Callback registered, total callbacks: %{public}d', this.callbacks.length);
  }

  // 移除回调函数
  public unregisterCallback(callback: () => void): void {
    this.callbacks = this.callbacks.filter(cb => cb !== callback);
    hilog.info(DOMAIN, 'TimerManager', 'Callback unregistered, total callbacks: %{public}d', this.callbacks.length);
  }
}

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    
    // 应用创建时启动计时器
    TimerManager.getInstance().start();
    floatWindowManager.showFloatWindow(this); // 显示浮窗
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
    
    // 应用销毁时停止计时器和浮窗
    TimerManager.getInstance().stop();
    floatWindowManager.hideFloatWindow(); // 隐藏浮窗
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    // 应用回到前台时隐藏浮窗
    floatWindowManager.hideFloatWindow();
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
    // 应用退到后台时显示浮窗
    floatWindowManager.showFloatWindow(this);
  }
}