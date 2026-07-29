# SAUC ASR 组件使用

字节跳动在线 ASR 大模型方案，基于 WebSocket 二进制流式协议。

## 音频规格

| 参数   | 值        | 说明                           |
| ---- | -------- | ---------------------------- |
| 采样率  | 16000 Hz | 16kHz                        |
| 位深   | 16bit    | S16LE (有符号小端)                |
| 声道   | 1        | 单声道                          |
| 编码   | PCM raw  | 无压缩裸流（传输时 GZIP 压缩）           |
| 帧大小  | 6400 字节  | 200ms 音频 = 16000 × 0.2 × 2字节 |
| 发送间隔 | 200ms    | 官方建议双向流式 200ms 最优            |

## 协议概述

SAUC 使用自定义二进制 WebSocket 协议：

```
帧结构: [4B Header] [4B Sequence] [4B PayloadSize] [Payload]

Header (4 bytes):
  byte0: (version << 4) | header_size_flag
  byte1: (message_type << 4) | flags
  byte2: (serialization << 4) | compression
  byte3: reserved
```

- 首帧：`CLIENT_FULL_REQUEST`，携带 JSON 配置（GZIP 压缩）
- 音频帧：`CLIENT_AUDIO_ONLY_REQUEST`，携带 PCM 数据（GZIP 压缩）
- 结束帧：负序列号 `NEG_WITH_SEQUENCE`，空 payload
- 响应：`SERVER_FULL_RESPONSE`，JSON 结果（GZIP 解压）

## 请求参数

`sendFullClientRequest` 中的 payload 配置：

```typescript
{
  user: { uid: 'visionbot' },
  audio: {
    format: 'pcm',      // 音频格式
    codec: 'raw',        // 编解码器
    rate: 16000,         // 采样率
    bits: 16,            // 位深
    channel: 1           // 声道数
  },
  request: {
    model_name: 'bigmodel',          // 模型名称
    enable_itn: true,               // 逆文本归一化（数字/日期等）
    enable_punc: true,              // 标点符号
    enable_ddc: false,              // 不使用 DDC
    show_utterances: true,          // 返回 utterance 级结果
    enable_nonstream: false,        // 流式模式
    result_type: 'single',          // 单结果
    end_window_size: 200,           // 结束窗口大小
    force_to_speech_time: 1000      // 强制语音时间(ms)
  }
}
```

## 核心接口

服务端返回 `utterances` 数组，取第一个元素：

- `definite: true` → 最终结果，累积到 `committedText`
- `definite: false` → 中间态，显示为 `committedText + partialText`

```typescript
import SaucAsrController from '../asr/SaucAsrController';

// 1. 初始化
const sauc = new SaucAsrController();
sauc.setResultListener({
  onAsrText: (text, isFinal) => {
    if (isFinal) {
      // 一句话最终结果
    } else {
      // 实时中间态
    }
  },
  onError: (err) => console.error(`ASR error: ${err}`),
  onClose: () => console.info('ASR closed')
});

// 2. 连接
await sauc.connect();

// 3. 持续发送音频（从 AudioCapturer readData 回调）
//    VAD 检测到说话时调用 sendAudio
audioCapturer.on('readData', (buffer: ArrayBuffer) => {
  sauc.sendAudio(buffer, false);  // isLastFrame=false
});

// 4. 一句话结束（VAD 检测到静音）
sauc.sendAudio(lastBuffer, true);  // isLastFrame=true 触发结束

// 5. 释放
await sauc.disconnect();
```

## 内部发送机制

`sendAudio` 不立即发送，而是放入内部 buffer，由 200ms 定时器取出 6400 字节为一帧发送。这保证了：

- 均匀的发送节奏，避免突发
- 自动合并小 chunk 或拆分大 chunk
- 结束时自动补发剩余数据 + 空结束包

## 注意事项

1. **连续识别**：当前实现为单次会话。连续识别需在 `onClose` 后重新 `connect`

