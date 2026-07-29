# JoyAI ASR 组件使用

私有部署在线 ASR 大模型方案，基于 WebSocket 的轻量文本+二进制混合协议。

## 音频规格

| 参数   | 值        |
| ---- | -------- |
| 采样率  | 16000 Hz |
| 位深   | 16bit    |
| 声道   | 1        |
| 编码   | PCM raw  |
| 帧大小  | 无限制      |
| 发送频率 | 实时       |

## 协议概述

JoyAI 方案使用标准 WebSocket，无自定义二进制帧头：

```
连接: wss://{host}/ws/asr?session_id={id}&continuous=1
上行音频: ws.send(ArrayBuffer)         // PCM16 裸流，二进制
上行控制: ws.send('{"type":"segment_end"}')  // JSON 文本
下行结果: ws.send('{"type":"result","text":"...","final":bool,"event":"..."}')  // JSON 文本
下行状态: {"type":"status","message":"connected","sample_rate":16000}
下行错误: {"type":"error","message":"..."}
```

### 连续模式

`continuous=1` 参数表示收到 final 后不停止连接。但服务端在 `segment_end` 后会关闭当前 ASR handler，需要客户端重新连接才能开始下一句。

## 服务端配置

在 `JoyaiAsrController.ets` 中配置：

```typescript
// 服务端地址（替换为你的实际部署地址）
export const JOYAI_HOST: string = 'u740374-ab00-773a9c97.westb.seetacloud.com:8443';

// 服务端期望的 PCM 采样率
export const ASR_SAMPLE_RATE: number = 16000;
```

## 核心接口

### JoyaiAsrController

```typescript
import JoyaiAsrController from '../asr/JoyaiAsrController';

// 1. 初始化（传入回调）
const ctrl = new JoyaiAsrController({
  onAsrResult: (text: string, final: boolean, event: string) => {
    // text: 转写文本
    // final: true=本句最终结果, false=中间态
    // event: 事件类型
  },
  onConnectionChange: (connected: boolean) => {
    // 连接状态变化
  },
  onError: (where: string, err: Error) => {
    // 错误处理
  }
});

// 2. 连接
await ctrl.connect();

// 3. 发送音频（从 AudioCapturer readData 回调直传）
audioCapturer.on('readData', (buffer: ArrayBuffer) => {
  ctrl.sendAudio(buffer);
});

// 4. 主动结束当前语音段（触发服务端产出 final）
await ctrl.endSegment();

// 5. 断开
await ctrl.disconnect();
```

## 结果回调语义

- `final: false` → 中间态结果，可实时显示
- `final: true` → 最终结果，一句话完整转写

## 注意事项

1. **连续性限制**：虽然 `continuous=1`，但服务端在 `segment_end` 后关闭 handler，实际连续识别可能需要重新连接
2. **音频直传**：readData 回调中的 buffer 可直接 send，无需切帧或压缩

