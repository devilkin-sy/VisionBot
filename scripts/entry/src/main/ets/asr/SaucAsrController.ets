import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import hilog from '@ohos.hilog';
import { util } from '@kit.ArkTS';
import {
  buildFullClientRequest,
  buildAudioOnlyRequest,
  parseServerResponse,
  SaucRequestPayload,
  SaucUserConfig,
  SaucAudioConfig,
  SaucRequestConfig,
  SaucParsedResponse,
  SaucResultItem,
} from './SaucProtocol';

const TAG: string = 'SaucAsrController';
const DOMAIN: number = 0xD001234;

// 200ms @ 16kHz * 16bit * mono = 6400 bytes（官方建议双向流式 200ms 最优）
const FRAME_SIZE: number = 6400;
const SEND_INTERVAL: number = 200;  // ms

// SAUC 鉴权配置
interface SaucConfig {
  appKey: string;
  accessKey: string;
  resourceId: string;
  url: string;
}

export interface SaucAsrResultListener {
  onAsrText: (text: string, isFinal: boolean) => void;
  onError: (error: string) => void;
  onClose: () => void;
}

/**
 * 火山引擎 SAUC 双向流式 ASR 控制器
 *
 * 连接与会话分离设计：
 * - WebSocket 连接是持久的，建立后可复用，不需要每段语音都重连
 * - 每个"识别会话" = 1 个 full client request + N 个 audio only request + 1 个负包
 * - 会话进行中（sessionActive=true）不允许发新的 full client request，否则服务端报 45000000
 * - 会话结束后（收到 isLast 响应）sessionActive=false，此时才可开始下一轮
 *
 * 典型使用方式：
 *   await controller.connect();                          // 应用启动时调用一次（只建连，不发 request）
 *   await controller.startSession();                     // 每段语音开始前调用（发 full client request）
 *   controller.sendAudio(frame1, false);                 // 流式写入音频
 *   controller.sendAudio(frame2, false);
 *   controller.sendAudio(lastFrame, true);               // 最后一帧触发负包
 *   // ... 等待 onAsrText(text, true) + isLast，会话结束 ...
 *   await controller.startSession();                     // 下一轮，复用连接
 *   controller.sendAudio(frame1, false);
 *   ...
 *   await controller.disconnect();                       // 应用退出时调用
 *
 * 注意：startSession 内部会等待上一个会话的 isLast 响应回来后才发新的 request，
 *      所以即使外部 onSpeechStart 触发得比 isLast 早，也不会重复发 request。
 *      pending 期间收到的音频会被缓冲，等新会话开始后一起发送。
 */
export default class SaucAsrController {
  private ws: webSocket.WebSocket | null = null;
  private isConnected: boolean = false;
  // ★ 当前是否有进行中的识别会话（发 full client request 后 true，收到 isLast 后 false）
  // 防止在会话进行中重复发 full client request 触发服务端 45000000 错误
  private sessionActive: boolean = false;
  // ★ 等待上一个会话 isLast 的 resolver 队列
  private sessionWaiters: Array<() => void> = [];

  private isFinishing: boolean = false;
  private isSending: boolean = false;
  private sendTimer: number = -1;

  private seq: number = 1;
  private audioBuffer: Uint8Array[] = [];
  private resultListener: SaucAsrResultListener | null = null;

  // 累积显示的最终文本（已确认的）
  private committedText: string = '';
  // 当前中间态文本
  private partialText: string = '';

  private readonly config: SaucConfig = {
    appKey: '3145572298',
    accessKey: '4HTs7lcaY1f1mMeItmFFYaffFkOndUoG',
    resourceId: 'volc.bigasr.sauc.duration',
    url: 'wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async'
  };

  public setResultListener(listener: SaucAsrResultListener | null): void {
    this.resultListener = listener;
  }

  private generateUUID(): string {
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c: string): string => {
      const r: number = Math.random() * 16 | 0;
      const v: number = c === 'x' ? r : (r & 0x3 | 0x8);
      return v.toString(16);
    });
  }

  /**
   * 建立 WebSocket 连接（应用启动时调用一次即可）
   * 只负责建连，**不发送 full client request**——由 startSession() 负责
   */
  public async connect(): Promise<void> {
    if (this.ws) {
      await this.disconnect();
    }

    // 重置所有状态
    this.stopSending();
    this.sessionActive = false;
    this.sessionWaiters = [];
    this.seq = 1;
    this.audioBuffer = [];
    this.isFinishing = false;
    this.isSending = false;
    this.committedText = '';
    this.partialText = '';

    this.ws = webSocket.createWebSocket();
    const wsUrl: string = this.config.url;
    hilog.info(DOMAIN, TAG, `Connecting to SAUC: ${wsUrl}`);

    this.ws.on('open', (err: BusinessError) => {
      if (err) {
        hilog.error(DOMAIN, TAG, `WS open fail: ${err.code}, ${err.message}`);
        if (this.resultListener) {
          this.resultListener.onError(`Connection failed: ${err.message}`);
        }
        return;
      }
      this.isConnected = true;
      // ★ 不在这里发 full client request，等外部调 startSession()
      hilog.info(DOMAIN, TAG, 'WS connected, ready for startSession()');
    });

    this.ws.on('message', (err: BusinessError<void>, value: string | ArrayBuffer) => {
      if (err) {
        hilog.error(DOMAIN, TAG, `WS message error: ${err.code}, ${err.message}`);
        return;
      }
      this.handleMessage(value);
    });

    this.ws.on('error', (err: BusinessError) => {
      hilog.error(DOMAIN, TAG, `WS error: code=${err.code}, message=${err.message}`);
      this.stopSending();
      this.sessionActive = false;
      this.rejectAllWaiters(`WebSocket error: ${err.message}`);
      if (this.resultListener) {
        this.resultListener.onError(`WebSocket error: ${err.message} (code=${err.code})`);
      }
      this.isConnected = false;
    });

    this.ws.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
      hilog.info(DOMAIN, TAG, `WS closed: ${value.code}, ${value.reason}`);
      this.stopSending();
      this.sessionActive = false;
      this.rejectAllWaiters('WebSocket closed');
      this.isConnected = false;
      if (this.resultListener) {
        this.resultListener.onClose();
      }
    });

    return new Promise((resolve, reject) => {
      const requestId: string = this.generateUUID();
      const header: Record<string, string> = {
        'X-Api-App-Key': this.config.appKey,
        'X-Api-Access-Key': this.config.accessKey,
        'X-Api-Resource-Id': this.config.resourceId,
        'X-Api-Request-Id': requestId
      };

      this.ws?.connect(wsUrl, { header: header }, (err: BusinessError, value: boolean) => {
        if (err) {
          reject(new Error(`SAUC WS connect fail: ${err.message}`));
        } else {
          // connect 回调成功即表示连接就绪，设 isConnected（on('open') 也会设，重复无害）
          this.isConnected = true;
          resolve();
        }
      });
    });
  }

  /**
   * 开始新一轮识别会话（复用已有 WebSocket 连接，不重新建连）
   *
   * 解决"45000000 重复发 full client request"的关键：
   * - 如果上一个会话还在进行（sessionActive=true），会等待 isLast 响应回来后再发新 request
   * - pending 期间收到的音频会被缓冲，新会话开始后一起发送
   *
   * 每段语音开始前调用此方法；语音结束时用 sendAudio(last, true) 触发负包判停。
   */
  public async startSession(): Promise<void> {
    // 未连接 → 先建连
    if (!this.ws || !this.isConnected) {
      hilog.info(DOMAIN, TAG, 'startSession: WS not connected, calling connect() first');
      await this.connect();
      // connect 成功后 isConnected=true，但没发 request，这里继续
      await this.beginNewSession();
      return;
    }

    // 已连接但上一个会话还没结束 → 等待 isLast
    if (this.sessionActive) {
      hilog.info(DOMAIN, TAG, 'startSession: previous session still active, waiting for isLast...');
      await new Promise<void>((resolve) => {
        this.sessionWaiters.push(resolve);
      });
      // isLast 触发后 sessionActive 已被置 false，waiter 已 resolve
      // 注意：此时 audioBuffer 里可能有 pending 期间收到的音频，不能清空
      hilog.info(DOMAIN, TAG, 'startSession: previous session ended, starting new one');
    }

    await this.beginNewSession();
  }

  /**
   * 实际发起新会话：重置 seq/文本（不清 audioBuffer），发 full client request
   */
  private async beginNewSession(): Promise<void> {
    // 只重置会话级状态，不清 audioBuffer（pending 期间可能已有音频）
    this.stopSending();
    this.seq = 1;
    this.committedText = '';
    this.partialText = '';
    this.isFinishing = false;
    this.isSending = false;

    await this.sendFullClientRequest();
    // sendFullClientRequest 成功后 sessionActive=true

    // 如果 pending 期间缓冲了音频，启动发送
    if (this.audioBuffer.length > 0) {
      hilog.info(DOMAIN, TAG, `beginNewSession: flushing ${this.audioBuffer.length} buffered chunks`);
      this.startSending();
    }
  }

  /**
   * 拒绝所有等待 isLast 的 waiter（用于 error/close 时）
   */
  private rejectAllWaiters(reason: string): void {
    if (this.sessionWaiters.length === 0) return;
    hilog.info(DOMAIN, TAG, `Rejecting ${this.sessionWaiters.length} session waiter(s): ${reason}`);
    const waiters = this.sessionWaiters.splice(0);
    for (const w of waiters) {
      w();
    }
  }

  private async sendFullClientRequest(): Promise<void> {
    if (!this.ws || !this.isConnected) {
      hilog.warn(DOMAIN, TAG, 'sendFullClientRequest: WS not ready, skip');
      return;
    }

    const payload: SaucRequestPayload = {
      user: { uid: 'visionbot' } as SaucUserConfig,
      audio: {
        format: 'pcm',
        codec: 'raw',
        rate: 16000,
        bits: 16,
        channel: 1
      } as SaucAudioConfig,
      request: {
        model_name: 'bigmodel',
        enable_itn: true,
        enable_punc: true,
        enable_ddc: false,
        show_utterances: true,
        enable_nonstream: false,
        result_type: 'single',
        end_window_size: 200,
        force_to_speech_time: 1000
      } as SaucRequestConfig
    };

    try {
      const request: ArrayBuffer = await buildFullClientRequest(this.seq, payload);
      this.seq++;
      this.ws.send(request);
      // ★ 标记会话进行中，防止重复发 request
      this.sessionActive = true;
      hilog.info(DOMAIN, TAG, `Full client request sent, seq=${this.seq - 1}, sessionActive=true`);
    } catch (e) {
      hilog.error(DOMAIN, TAG, `sendFullClientRequest failed: ${e}`);
      if (this.resultListener) {
        this.resultListener.onError(`Full client request failed: ${e}`);
      }
    }
  }

  /**
   * 写入音频数据
   * - session 未激活时（上一个会话已结束、新会话还没开始），音频会被缓冲，等 startSession 后发送
   * - session 激活时，音频进 buffer 并启动发送循环
   */
  public sendAudio(audioData: ArrayBuffer, isLastFrame: boolean): void {
    if (!this.ws || !this.isConnected) {
      hilog.warn(DOMAIN, TAG, 'sendAudio: WS not connected, drop audio');
      return;
    }

    const uint8Data: Uint8Array = new Uint8Array(audioData);
    this.audioBuffer.push(uint8Data);

    if (isLastFrame) {
      this.isFinishing = true;
    }

    // ★ 只有 session 激活才启动发送，否则只缓冲（等 startSession 触发 beginNewSession 里启动）
    if (this.sessionActive && !this.isSending) {
      this.startSending();
    }
  }

  private startSending(): void {
    if (this.isSending) {
      return;
    }
    this.isSending = true;
    this.sendNextFrame();
  }

  private stopSending(): void {
    this.isSending = false;
    if (this.sendTimer !== -1) {
      clearTimeout(this.sendTimer);
      this.sendTimer = -1;
    }
  }

  private sendNextFrame(): void {
    if (!this.isSending || !this.ws || !this.isConnected) {
      return;
    }

    // 没有数据且非结束 -> 等待
    if (this.audioBuffer.length === 0 && !this.isFinishing) {
      this.sendTimer = setTimeout(() => {
        this.sendNextFrame();
      }, SEND_INTERVAL) as number;
      return;
    }

    // 正在结束且 buffer 已空 -> 发送空的负包
    if (this.audioBuffer.length === 0 && this.isFinishing) {
      this.sendLastEmptyPacket();
      this.stopSending();
      return;
    }

    // 从 buffer 中取出 FRAME_SIZE 字节
    let dataToSend: Uint8Array | null = null;
    const firstChunk: Uint8Array = this.audioBuffer[0];

    if (firstChunk.length >= FRAME_SIZE) {
      dataToSend = firstChunk.subarray(0, FRAME_SIZE);
      const remaining: Uint8Array = firstChunk.subarray(FRAME_SIZE);
      if (remaining.length > 0) {
        this.audioBuffer[0] = remaining;
      } else {
        this.audioBuffer.shift();
      }
    } else {
      // 合并多个 chunk 直到达到 FRAME_SIZE
      let combined: Uint8Array = firstChunk;
      this.audioBuffer.shift();

      while (combined.length < FRAME_SIZE && this.audioBuffer.length > 0) {
        const nextChunk: Uint8Array = this.audioBuffer[0];
        const newCombined: Uint8Array = new Uint8Array(combined.length + nextChunk.length);
        newCombined.set(combined);
        newCombined.set(nextChunk, combined.length);
        combined = newCombined;
        this.audioBuffer.shift();
      }

      if (combined.length >= FRAME_SIZE) {
        dataToSend = combined.subarray(0, FRAME_SIZE);
        const remaining: Uint8Array = combined.subarray(FRAME_SIZE);
        if (remaining.length > 0) {
          this.audioBuffer.unshift(remaining);
        }
      } else {
        // 数据不够 FRAME_SIZE
        this.audioBuffer.unshift(combined);
        // 如果正在结束，不够一帧也发
        if (this.isFinishing) {
          dataToSend = combined;
          this.audioBuffer.shift();
        } else {
          this.sendTimer = setTimeout(() => {
            this.sendNextFrame();
          }, SEND_INTERVAL) as number;
          return;
        }
      }
    }

    if (dataToSend) {
      // 判断是否是最后一包
      const isLast: boolean = this.isFinishing && this.audioBuffer.length === 0;
      this.sendAudioFrame(dataToSend, isLast);
    }

    // 继续下一帧
    if (!this.isFinishing || this.audioBuffer.length > 0) {
      this.sendTimer = setTimeout(() => {
        this.sendNextFrame();
      }, SEND_INTERVAL) as number;
    } else {
      this.stopSending();
    }
  }

  private async sendAudioFrame(data: Uint8Array, isLast: boolean): Promise<void> {
    if (!this.ws) {
      return;
    }

    const audioBuffer: ArrayBuffer = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
    const currentSeq: number = this.seq;
    try {
      const request: ArrayBuffer = await buildAudioOnlyRequest(currentSeq, audioBuffer, isLast);
      this.ws.send(request);
      hilog.info(DOMAIN, TAG, `Audio frame sent, seq=${currentSeq}, size=${audioBuffer.byteLength}, isLast=${isLast}`);
      if (!isLast) {
        this.seq++;
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, `sendAudioFrame failed: ${e}`);
    }
  }

  private async sendLastEmptyPacket(): Promise<void> {
    if (!this.ws) {
      return;
    }

    const currentSeq: number = this.seq;
    try {
      const emptyBuffer: ArrayBuffer = new ArrayBuffer(0);
      const request: ArrayBuffer = await buildAudioOnlyRequest(currentSeq, emptyBuffer, true);
      this.ws.send(request);
      hilog.info(DOMAIN, TAG, `Last empty packet sent, seq=${currentSeq}`);
    } catch (e) {
      hilog.error(DOMAIN, TAG, `sendLastEmptyPacket failed: ${e}`);
    }
  }

  private async handleMessage(value: string | ArrayBuffer): Promise<void> {
    if (typeof value === 'string') {
      hilog.error(DOMAIN, TAG, `Unexpected string message: ${value}`);
      return;
    }

    try {
      const response: SaucParsedResponse = await parseServerResponse(value);

      if (response.code !== 0) {
        hilog.error(DOMAIN, TAG, `Server error: code=${response.code}`);
        if (this.resultListener) {
          this.resultListener.onError(`Server error code: ${response.code}`);
        }
        return;
      }

      if (!response.payload) {
        return;
      }

      const resultItems: SaucResultItem[] | undefined = response.payload.result.utterances;
      if (!resultItems || resultItems.length === 0) {
        return;
      }

      const firstResult: SaucResultItem = resultItems[0];
      const text: string = firstResult.text ?? '';

      if (text.length === 0) {
        return;
      }

      const isDefinite: boolean = firstResult.definite === true;

      if (isDefinite) {
        this.committedText += text;
        this.partialText = '';
        if (this.resultListener) {
          this.resultListener.onAsrText(this.committedText, true);
        }
        hilog.info(DOMAIN, TAG, `ASR final: ${text}, committed: ${this.committedText}`);
      } else {
        this.partialText = text;
        const display: string = this.committedText.length > 0
          ? `${this.committedText}\n${this.partialText}`
          : this.partialText;
        if (this.resultListener) {
          this.resultListener.onAsrText(display, false);
        }
        hilog.info(DOMAIN, TAG, `ASR partial: ${text}`);
      }

      if (response.isLast) {
        // ★ 会话正式结束：标记 sessionActive=false，唤醒等待中的 startSession
        // 注意：不清空 audioBuffer/committedText，因为 pending 期间可能已有音频进来
        // 新会话由 beginNewSession 负责重置
        hilog.info(DOMAIN, TAG, 'Last response received, session ended.');
        this.sessionActive = false;
        this.isFinishing = false;
        this.isSending = false;
        this.stopSending();
        // 唤醒等待新会话的 startSession
        const waiters = this.sessionWaiters.splice(0);
        for (const w of waiters) {
          w();
        }
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, `handleMessage error: ${e}`);
    }
  }

  /**
   * 完全断开连接并释放资源（应用退出时调用）
   * 会先把剩余音频作为最后一帧发出去，再关闭 WebSocket
   */
  public async disconnect(): Promise<void> {
    this.stopSending();
    this.rejectAllWaiters('disconnect called');

    if (this.ws && this.isConnected) {
      if (this.sessionActive && !this.isFinishing) {
        this.isFinishing = true;
        if (this.audioBuffer.length > 0) {
          let totalLen: number = 0;
          for (const chunk of this.audioBuffer) {
            totalLen += chunk.length;
          }
          const remaining: Uint8Array = new Uint8Array(totalLen);
          let off: number = 0;
          for (const chunk of this.audioBuffer) {
            remaining.set(chunk, off);
            off += chunk.length;
          }
          this.audioBuffer = [];
          await this.sendAudioFrame(remaining, true);
        } else {
          await this.sendLastEmptyPacket();
        }
      }

      try {
        await this.ws.close();
      } catch (e) {
        hilog.error(DOMAIN, TAG, `WS close error: ${e}`);
      }
      this.ws = null;
    }

    this.isConnected = false;
    this.sessionActive = false;
    this.isFinishing = false;
    this.audioBuffer = [];
  }
}
