import audio from '@ohos.multimedia.audio';
import hilog from '@ohos.hilog';

const TAG: string = 'AudioDeviceManager';
const DOMAIN: number = 0xD001234;

export default class AudioDeviceManager {
  private audioSessionManager: audio.AudioSessionManager;
  private audioRoutingManager: audio.AudioRoutingManager;
  private currentDevice?: audio.AudioDeviceDescriptor;
  private deviceList: audio.AudioDeviceDescriptors = [];
  private deviceChangeListeners: Array<() => void> = [];

  // 设备变更监听回调
  private availableDeviceChangeCallback = (deviceChanged: audio.DeviceChangeAction) => {
    this.deviceList = deviceChanged.deviceDescriptors;
    hilog.info(DOMAIN, TAG, `当前可用设备: ${JSON.stringify(this.deviceList)}`);
    // 通知所有监听器设备发生变化
    this.deviceChangeListeners.forEach(listener => listener());
  };

  constructor() {
    const audioManager = audio.getAudioManager();
    this.audioSessionManager = audioManager.getSessionManager();
    this.audioRoutingManager = audioManager.getRoutingManager();

    // 注册设备变更监听(AI Glasses & FreeBuds)
    this.audioSessionManager.on('availableDeviceChange',
      audio.DeviceUsage.MEDIA_INPUT_DEVICES,
      this.availableDeviceChangeCallback);
  }

  // 获取设备列表
  getDeviceList() {
    return this.deviceList;
  }

  // 销毁时移除监听
  destroy() {
    this.audioSessionManager.off('availableDeviceChange',
      this.availableDeviceChangeCallback); // AI Glasses & FreeBuds
  }

  // 获取可用输入设备
  async refreshDevices() {
    try {
      this.deviceList = this.audioSessionManager.getAvailableDevices(
        audio.DeviceUsage.MEDIA_INPUT_DEVICES
      ); // AI Glasses & FreeBuds
      console.log(`get supported input devices: ${(this.deviceList)}`);
    } catch (err) {
      console.error(`获取设备失败 Code: ${(err as BusinessError).code}`);
    }
  }
  // 选择指定设备
  async selectInputDevice(device: audio.AudioDeviceDescriptor) {
    try {
      await this.audioSessionManager.selectMediaInputDevice(device);
      this.currentDevice = device;
      hilog.info(DOMAIN, TAG, `成功选择设备: ${device.deviceType}`);
      return true;
    } catch (e) {
      hilog.error(DOMAIN, TAG, `设备选择失败: ${JSON.stringify(e)}`);
      return false;
    }
  }

  // 获取当前设备
  getCurrentDevice(): audio.AudioDeviceDescriptor | undefined {
    return this.audioSessionManager.getSelectedMediaInputDevice();
  }

  // 注册设备变化监听器
  registerDeviceChangeListener(listener: () => void): void {
    if (!this.deviceChangeListeners.includes(listener)) {
      this.deviceChangeListeners.push(listener);
    }
  }

  // 注销设备变化监听器
  unregisterDeviceChangeListener(listener: () => void): void {
    const index = this.deviceChangeListeners.indexOf(listener);
    if (index > -1) {
      this.deviceChangeListeners.splice(index, 1);
    }
  }

  // 获取设备类型的中文名称
  getDeviceTypeName(deviceType: audio.DeviceType, deviceName: string): string {
    switch (deviceType) {
      case audio.DeviceType.MIC:
        return "内置麦克风";
      case audio.DeviceType.BLUETOOTH_SCO:
        return "蓝牙设备SCO";
      case audio.DeviceType.BLUETOOTH_A2DP:
        return "蓝牙设备A2DP";
      case audio.DeviceType.WIRED_HEADSET:
        return "有线耳机";
      case audio.DeviceType.NEARLINK:
        return "星闪设备";
      case 15:
        return "AI眼镜";
      default:
        return "未知设备";
    }
  }
}

export const audioDeviceManager = new AudioDeviceManager();