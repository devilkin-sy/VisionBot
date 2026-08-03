# 主程序使用 DelegationManager

在已有的 SystemChunk 集成基础上，DelegationManager 仅增加 3 处调用。

## 初始化

SystemChunk 初始化旁边，增加 DelegationManager 初始化：

```TypeScript
// 已有
private dataCenter: SystemChunk = new SystemChunk(
  new OpenAICompatProvider('summary-api-key', 'https://api.openai.com/v1'),
  'gpt-4o', 'gpt-4o'
)

// 新增：独立 provider，用于后台委派任务
private delegationMgr: DelegationManager = new DelegationManager(
  new OpenAICompatProvider('background-api-key', 'http://your-background-server/v1'),
  'background-model-name'
)
```

## 主循环中新增的 3 处调用

以 SystemChunk 的调用为锚点标注相对位置：

```
onFrameTick:
  dataCenter.appendFrame(image, timeRange, queryText)        // 已有

  if (!dataCenter.hasCurrentQuery()) {
    dataCenter.appendAssistantResponse('</silence>', ...)     // 已有
    return
  }

  await dataCenter.prepareForInference()                      // 已有
  const handoffs = delegationMgr.prepareForInference()        // ★ 新增 1：紧跟其后

  const messages = dataCenter.buildMessages()                // 已有
  const response = await vlProvider.chatRaw(...)              // 已有

  dataCenter.appendAssistantResponse(response.content, ...)   // 已有
  const fg = delegationMgr.handleResponse(response.content)   // ★ 新增 2：紧跟其后

  // TTS 播报（见下方 IO 说明）
```

## DelegationManager 的输入输出（主生命周期视角）

### `prepareForInference(): DelegationHandoff[]`

**输入**：无（纯非阻塞，不等任何 task）

**输出**：`DelegationHandoff[]`，FIFO 队列中所有已完成的结果。可能为空数组。

```TypeScript
interface DelegationHandoff {
  taskId: string      // 任务 ID
  question: string    // 委托的问题
  summary: string     // 压缩后的结果摘要（≤3500 字符）
}
```

**主程序用途**：直接消费，用于 UI 展示或其他处理。不回注 SystemChunk。

### `handleResponse(rawText: string): string | null`

**输入**：VL 模型的原始输出文本（同一个文本已传给 `dataCenter.appendAssistantResponse`）

**输出**：
- `null`：无 delegation，主程序走正常 TTS 播报流程
- `string`：有 delegation，返回 foregroundText，主程序应播报此文本而非原始 VL 输出

```TypeScript
// foregroundText 固定为：
// "</response> 这个问题需要调用后台模型，请稍等，你可以在此期间继续向我提问"
```

**副作用**：如有 delegation，内部 fire-and-forget 启动异步 background task。主程序不等待。

## TTS 播报逻辑

```TypeScript
const fg = delegationMgr.handleResponse(response.content)

if (fg !== null) {
  // 有 delegation：播报 foregroundText 中的 payload
  // foregroundText 格式为 "</response> 请稍等..."，需提取 </response> 后的部分
  const payload = extractPayload(fg)
  if (payload) TTSManager.speakChunk(1, payload, id)
} else {
  // 无 delegation：正常提取 payload 播报
  const payload = extractPayload(response.content)
  if (payload) TTSManager.speakChunk(1, payload, id)
}
```

## 与 SystemChunk 的关系

DelegationManager 只**读取** VL 输出文本，不调用 SystemChunk 的任何接口。两者完全解耦。
