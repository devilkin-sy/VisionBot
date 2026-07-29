import webSocket from '@ohos.net.webSocket';
import { BusinessError } from '@ohos.base';
import hilog from '@ohos.hilog';

const TAG: string = 'JoyaiAsrController';
const DOMAIN: number = 0xFF00;

/**
 * JoyAI 私有部署 ASR 服务端地址（H800 部署，HTTPS+WSS）。
 * 替换为你的实际服务端地址。
 */
export const JOYAI_HOST: string = 'u740374-ab00-773a9c97.westb.seetacloud.com:8443';

/**
 * 服务端 ASR 期望的 PCM 采样率：16000, S16LE, mono
 */
export const ASR_SAMPLE_RATE: number = 16000;

export interface JoyaiAsrResultListener {
  /** ASR 转写结果（partial / final） */
  onAsrResult?: (text: string, final: boolean, event: string) => void;
  /** 连接状态变化 */
  onConnectionChange?: (connected: boolean) => void;
  /** 错误回调 */
  onError?: (where: string, err: BusinessError | Error) => void;
}

interface WsMessageValue {
  data: string | ArrayBuffer;
}

// on('message') 回调签名随版本不同：旧版直接给 string|ArrayBuffer，新版包成 {data:...}
function normalizeWsPayload(value: Object): string | ArrayBuffer {
  const v = value as WsMessageValue;
  if (v && typeof v.data !== 'undefined') {
    return v.data;
  }
  if (typeof value === 'string') {
    return value;
  }
  return value as ArrayBuffer;
}

function safeParseJson(text: string): Record<string, Object> | null {
  try {
    return JSON.parse(text) as Record<string, Object>;
  } catch (e) {
    return null;
  }
}

/**
 * JoyAI 在线 ASR 控制器。
 *
 * 从 JoyAI-VL-Interaction 项目提取的独立 ASR 逻辑。
 * 通过 WebSocket 连接私有部署的 ASR 大模型服务端，
 * 上行发送 PCM16 裸流，下行接收 JSON 文本转写结果。
 *
 * 协议：
 * - 连接：wss://{host}/ws/asr?session_id=xxx&continuous=1
 * - 上行音频：二进制 PCM16 裸流（16kHz, S16LE, mono），直接 ws.send(ArrayBuffer)
 * - 下行结果：JSON 文本 {"type":"result","text":"...","final":true/false,"event":"..."}
 * - 结束语音段：JSON {"type":"segment_end"}，服务端产出 final 后关闭 handler
 * - 连续模式：continuous=1，收到 final 不停止连接
 */
export default class JoyaiAsrController {
  private readonly sessionId: string;
  private readonly listener: JoyaiAsrResultListener;

  private ws: webSocket.WebSocket | null = null;
  private isOpen: boolean = false;

  constructor(listener: JoyaiAsrResultListener, sessionId?: string) {
    this.listener = listener;
    this.sessionId = sessionId ?? JoyaiAsrController.genSessionId();
  }

  private static genSessionId(): string {
    return 'visionbot-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 8);
  }

  getSessionId(): string { return this.sessionId; }
  isOpen_(): boolean { return this.isOpen; }

  private buildUrl(): string {
    // continuous=1：收到 final 不停止连接，连续识别
    return `wss://${JOYAI_HOST}/ws/asr?session_id=${this.sessionId}&continuous=1`;
  }

  // 等待 open 事件，超时则 reject
  private waitOpen(timeoutMs: number): Promise<void> {
    return new Promise<void>((resolve, reject) => {
      const start = Date.now();
      const tick = () => {
        if (this.isOpen) {
          resolve();
          return;
        }
        if (Date.now() - start > timeoutMs) {
          reject(new Error('asr ws open timeout'));
          return;
        }
        setTimeout(tick, 80);
      };
      tick();
    });
  }

  /**
   * 连接 ASR WebSocket。
   * 连接成功后即可调用 sendAudio 发送 PCM 数据。
   */
  async connect(): Promise<void> {
    if (this.ws) {
      throw new Error('asr ws already exists, call disconnect first');
    }
    const ws = webSocket.createWebSocket();
    this.ws = ws;

    ws.on('open', () => {
      this.isOpen = true;
      hilog.info(DOMAIN, TAG, `[asr] open session=${this.sessionId}`);
      this.listener.onConnectionChange?.(true);
    });
    ws.on('message', (err: BusinessError, value: Object) => {
      if (err) {
        this.listener.onError?.('asr.msg', err);
        return;
      }
      this.handleMessage(normalizeWsPayload(value));
    });
    ws.on('close', () => {
      this.isOpen = false;
      hilog.info(DOMAIN, TAG, `[asr] close`);
      this.listener.onConnectionChange?.(false);
    });
    ws.on('error', (err: BusinessError) => {
      this.listener.onError?.('asr', err);
    });

    const url = this.buildUrl();
    hilog.info(DOMAIN, TAG, `[asr] connecting to ${url}`);
    return ws.connect(url, { header: { 'Origin': `https://${JOYAI_HOST}` } })
      .then((ok: boolean) => {
        if (!ok) throw new Error('asr ws connect request failed');
        return this.waitOpen(10000);
      })
      .catch((e: BusinessError) => {
        this.ws = null;
        throw new Error(`asr ws: ${e.message}`);
      });
  }

  private handleMessage(data: string | ArrayBuffer) {
    if (typeof data !== 'string') return;
    const msg = safeParseJson(data);
    if (!msg) return;
    const type = msg.type as string;
    if (type === 'result') {
      const text = String(msg.text ?? '');
      const isFinal = msg.final === true;
      const event = String(msg.event ?? '');
      this.listener.onAsrResult?.(text, isFinal, event);
    } else if (type === 'status') {
      // 连接就绪：{"type":"status","message":"connected","sample_rate":16000}
      hilog.info(DOMAIN, TAG, `[asr] status: ${msg.message ?? ''}`);
    } else if (type === 'error') {
      this.listener.onError?.('asr.srv', new Error(String(msg.message ?? msg.error ?? 'asr error')));
    }
  }

  /**
   * 发送 PCM16 音频裸流。
   * 服务端按 1280 字节切片转发给上游 ASR 模型。
   *
   * @param pcm 16kHz, S16LE, mono 的 PCM 数据
   * @returns 是否发送成功
   */
  sendAudio(pcm: ArrayBuffer): Promise<boolean> {
    if (!this.ws || !this.isOpen) return Promise.resolve(false);
    return this.ws.send(pcm)
      .catch((e: BusinessError) => {
        this.listener.onError?.('asr.send', e);
        return false;
      });
  }

  /**
   * 主动结束当前语音段，让服务端产出 final 结果。
   * 服务端收到后会结束当前 ASR handler 并返回 final，
   * continuous=1 模式下连接保持，可继续下一句。
   */
  endSegment(): Promise<boolean> {
    if (!this.ws || !this.isOpen) return Promise.resolve(false);
    return this.ws.send(JSON.stringify({ type: 'segment_end' }))
      .catch(() => false);
  }

  /**
   * 断开 ASR WebSocket 连接。
   */
  async disconnect(): Promise<void> {
    const ws = this.ws;
    if (!ws) {
      this.isOpen = false;
      return;
    }
    this.ws = null;
    try { await ws.close(); } catch (e) { /* ignore */ }
    this.isOpen = false;
  }
}
