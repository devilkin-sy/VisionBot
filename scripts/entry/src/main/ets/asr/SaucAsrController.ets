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

export default class SaucAsrController {
  private ws: webSocket.WebSocket | null = null;
  private isConnected: boolean = false;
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

  public async connect(): Promise<void> {
    if (this.ws) {
      await this.disconnect();
    }

    // 重置状态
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
      hilog.info(DOMAIN, TAG, 'WS connected, sending full client request');
      this.sendFullClientRequest();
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
      if (this.resultListener) {
        this.resultListener.onError(`WebSocket error: ${err.message} (code=${err.code})`);
      }
      this.isConnected = false;
    });

    this.ws.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
      hilog.info(DOMAIN, TAG, `WS closed: ${value.code}, ${value.reason}`);
      this.stopSending();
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
          resolve();
        }
      });
    });
  }

  private async sendFullClientRequest(): Promise<void> {
    if (!this.ws || !this.isConnected) {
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
      hilog.info(DOMAIN, TAG, `Full client request sent, seq=${this.seq - 1}`);
    } catch (e) {
      hilog.error(DOMAIN, TAG, `sendFullClientRequest failed: ${e}`);
      if (this.resultListener) {
        this.resultListener.onError(`Full client request failed: ${e}`);
      }
    }
  }

  public sendAudio(audioData: ArrayBuffer, isLastFrame: boolean): void {
    if (!this.ws || !this.isConnected) {
      return;
    }

    const uint8Data: Uint8Array = new Uint8Array(audioData);
    this.audioBuffer.push(uint8Data);

    if (isLastFrame) {
      this.isFinishing = true;
    }

    if (!this.isSending) {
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
        hilog.info(DOMAIN, TAG, 'Last response received');
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, `handleMessage error: ${e}`);
    }
  }

  public async disconnect(): Promise<void> {
    this.stopSending();

    if (this.ws && this.isConnected) {
      if (!this.isFinishing) {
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
    this.isFinishing = false;
    this.audioBuffer = [];
  }
}
