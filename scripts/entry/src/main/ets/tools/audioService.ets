import audio from '@ohos.multimedia.audio'
import speechRecognizer from '@hms.ai.speechRecognizer';
import hilog from '@ohos.hilog';
import promptAction from '@ohos.promptAction';

import { AudioDeviceManager } from './audioDeviceManager'

const TAG: string = 'AudioService';
const DOMAIN: number = 0xFF00;

// VAD 参数
const ENERGY_THRESHOLD: number = 600;        // RMS 能量阈值（16bit PCM，按设备实测调整）
const WARMUP_FRAMES: number = 25;             // 25 帧 ≈ 500ms

const SPEECH_START_FRAMES: number = 5;       // 连续 N 帧超阈值 → 开始说话（~60ms）
const SILENCE_END_FRAMES: number = 20;       // 连续 M 帧低于阈值 → 说完话（~300ms 尾静音）
const PRE_BUFFER_FRAMES: number = 5;         // 预缓冲帧数（保留说话前的音频，避免切掉首字）
enum VadState {
  IDLE,           // 等待声音
  SPEAKING,       // 正在说话
}

export interface AudioServiceOptions {
  /** 检测到开始说话时触发（用于停止 TTS 等） */
  onSpeechDetected?: () => void;
  /** 检测到一句话结束（ASR onComplete）时触发 */
  onSpeechEnd?: () => void;
}

@Observed
export class audioService {
  resultText: string = ''
  onSpeechDetected: (() => void) | null = null

  private isRecording: boolean = false
  private textReady: boolean = false
  private asrEngine: speechRecognizer.SpeechRecognitionEngine | undefined = undefined
  private sessionId: string = 'voice2text' + Date.now()
  private audioParam: speechRecognizer.AudioInfo = {
    audioType: 'pcm',
    sampleRate: 16000,
    soundChannel: 1,
    sampleBit: 16
  }
  private asrListenExtraParam: Record<string, Object> = {
    "recognitionMode": 1,
    "vadEnd": 600,
    'maxAudioDuration': 50000
  }
  private recognizerParams: speechRecognizer.StartParams = {
    sessionId: this.sessionId,
    audioInfo: this.audioParam,
    extraParams: this.asrListenExtraParam
  }
  private audioCapturer: audio.AudioCapturer | null = null
  private audioStreamInfo: audio.AudioStreamInfo = {
    samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
    channels: audio.AudioChannel.CHANNEL_1,
    sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
    encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
  }
  private audioCapturerInfo: audio.AudioCapturerInfo = {
    source: audio.SourceType.SOURCE_TYPE_VOICE_COMMUNICATION,
    capturerFlags: 0
  }
  private audioCapturerOptions: audio.AudioCapturerOptions = {
    streamInfo: this.audioStreamInfo,
    capturerInfo: this.audioCapturerInfo
  }
  // asr队列
  protected asrSessionActive: boolean = false;
  // VAD
  // 保存 readData 回调引用，off 时需要传入同一引用
  private readDataCallback: ((buffer: ArrayBuffer) => void) | null = null;
  private warmupRemaining: number = 0;

  // VAD 状态
  private vadState: VadState = VadState.IDLE;
  private consecutiveActiveFrames: number = 0;
  private consecutiveSilentFrames: number = 0;

  // 循环预缓冲（保留说话前若干帧）
  private preBuffer: ArrayBuffer[] = [];

  // 配置（子类可直接覆盖成员值，或运行时 set）
  protected energyThreshold: number = ENERGY_THRESHOLD;
  protected speechStartFrames: number = SPEECH_START_FRAMES;
  protected silenceEndFrames: number = SILENCE_END_FRAMES;

  // 噪声底校准状态
  private calibrating: boolean = false;
  private calibrateSamples: number[] = [];
  private calibrateTarget: number = 0;
  private calibrateResolve: (() => void) | null = null;

  constructor(opts?: AudioServiceOptions) {
    if (opts?.onSpeechDetected) {
      this.onSpeechDetected = opts.onSpeechDetected;
    }
  }

  initAudioService() {
    this.initEngine()
    this.initAudioStream()
  }

  // 初始化asr引擎
  private initEngine() {
    let extraParam: Record<string, Object> = { "locate": "CN", "recognizerMode": "short" };
    let initParamsInfo: speechRecognizer.CreateEngineParams = {
      language: 'zh-CN',
      online: 1,
      extraParams: extraParam
    };

    speechRecognizer.createEngine(initParamsInfo, (err: BusinessError, engine: speechRecognizer.SpeechRecognitionEngine) => {
      if (!err) {
        hilog.info(DOMAIN, TAG, '引擎创建成功');
        this.asrEngine = engine
        this.setListener();
      } else {
        hilog.error(DOMAIN, TAG, `引擎创建失败: ${err.message}`);
      }
    });
  }

  // 设置asr回调
  private setListener() {
    if (!this.asrEngine) return

    let listener: speechRecognizer.RecognitionListener = {
      onStart: (sessionId: string, eventMessage: string) => {
        if (this.onSpeechDetected) {
          this.onSpeechDetected()
        }
        hilog.info(DOMAIN, TAG, `识别开始: ${sessionId}`)
      },
      onEvent: (sessionId: string, eventCode: number, eventMessage: string) => {
        hilog.info(DOMAIN, TAG, `事件: ${eventCode} - ${eventMessage}`)
      },
      onResult: (sessionId: string, result: speechRecognizer.SpeechRecognitionResult) => {
        hilog.info(DOMAIN, TAG, `识别结果: ${JSON.stringify(result)}`)
        if (result.result && result.result.trim() !== '') {
          // 修改为后续输入
          this.resultText = result.result
        }
      },
      onComplete: (sessionId: string, eventMessage: string) => {
        this.asrSessionActive = false
        this.textReady = true
        this.isRecording = false
        hilog.info(DOMAIN, TAG, `识别完成: ${eventMessage}`)
      },
      onError: (sessionId: string, errorCode: number, errorMessage: string) => {
        this.asrSessionActive = false
        hilog.error(DOMAIN, TAG, `识别错误: ${errorCode} - ${errorMessage}`)
      }
    };

    this.asrEngine.setListener(listener);
  }

  getCurrentText(): string {
    if (this.textReady) {
      this.textReady = false
      this.restartRecording()
      return this.resultText
    }
    return ''
  }

  clearText() {
    if (this.resultText != '') {
      this.resultText = ''
    }
    this.textReady = false
  }

  private restartRecording() {
    // 重新启动录音
    this.asrEngine?.startListening(this.recognizerParams)
    this.isRecording = true
    hilog.info(DOMAIN, TAG, `重新启动录音`)
  }

  // 音频相关功能
  private initAudioStream() {
    // 创建音频采集器
    audio.createAudioCapturer(this.audioCapturerOptions, (err, capturer) => {
      if (err) {
        hilog.error(DOMAIN, TAG, `创建音频采集器失败: ${err.code}, ${err.message}`);
        this.isRecording = false
        return;
      }

      this.audioCapturer = capturer;
    })

    AudioDeviceManager.refreshDevices()
    const devList = AudioDeviceManager.getDeviceList()
    if (devList) {
      const targetDev = devList.find(dev => dev.displayName === 'AI Glasses')
      if (targetDev) {
        AudioDeviceManager.selectInputDevice(targetDev)
      }
    }
  }

  async startRecording() {
    this.textReady = false
    if (!this.asrEngine) {
      promptAction.showToast({ message: '引擎未就绪', duration: 2000, bottom: 200})
      return
    }

    if (this.isRecording) return
    this.isRecording = true

    // 开始识别会话
    try {
      this.asrEngine.startListening(this.recognizerParams);
    } catch (err) {
      hilog.error(DOMAIN, TAG, `启动识别失败: ${err.message}`)
      this.isRecording = false;
      return;
    }

    if (!this.audioCapturer) {
      this.audioCapturer = await audio.createAudioCapturer(this.audioCapturerOptions);
    }
    // 启动采集
    if (this.audioCapturer) {
      this.readDataCallback = (buffer: ArrayBuffer) => {
        this.handleAudioData(buffer);
      };
      // 设置音频数据回调
      this.audioCapturer.on('readData', this.readDataCallback);

      this.warmupRemaining = WARMUP_FRAMES;
      this.audioCapturer.start((err: BusinessError) => {
        if (err) {
          hilog.error(DOMAIN, TAG, '启动录音失败');
          this.isRecording = false;
        } else {
          this.isRecording = true;
          this.vadState = VadState.IDLE;
          this.preBuffer = [];
          hilog.info(DOMAIN, TAG, '录音已开始');
        }
      });
      // await this.calibrateNoiseFloor(50)
    }
  }

  async stopRecording() {
    // 结束识别
    if (this.asrEngine) {
      try {
        this.asrEngine.finish(this.sessionId);
      } catch (err) {
        hilog.error(DOMAIN, TAG, `结束识别失败: ${err.message}`);
      }
    }

    if (!this.isRecording) return;
    this.isRecording = false;

    // 停止音频采集
    if (this.audioCapturer) {
      // 先取消回调订阅，避免 stop 后还收到残留回调
      if (this.readDataCallback !== null) {
        try {
          this.audioCapturer.off('readData', this.readDataCallback);
        } catch (e) {
          // off 可能因状态问题抛错，忽略
        }
        this.readDataCallback = null;
      }

      if (this.audioCapturer.state.valueOf() === audio.AudioState.STATE_RUNNING) {
        this.audioCapturer.stop((err: BusinessError) => {
          if (!err) {
            this.preBuffer = [];
            hilog.info(DOMAIN, TAG, '录音已停止');
          }
        });
      }
      // 直接release capturer方便重启
      this.audioCapturer.release((err: BusinessError) => {
        if (err) {
          hilog.warn(DOMAIN, TAG, `release 抔误: ${err.message}`);
        } else {
          this.audioCapturer = null
          hilog.info(DOMAIN, TAG, '录音已释放');
        }
      })
    }
  }

  private releaseAudioStream() {
    // 释放采集器
    if (this.audioCapturer) {
      this.audioCapturer.release((err: BusinessError) => {
        this.isRecording = false
        if (!err) {
          hilog.info(DOMAIN, TAG, '采集器已释放');
        }
      });
    }
  }

  async releaseAudioService() {
    if (this.asrEngine) {
      this.asrEngine.shutdown()
      this.asrEngine = undefined
    }
    this.releaseAudioStream()
  }

  // ============================================================
  // readData 回调入口（轻量处理，不阻塞采集线程）
  // ============================================================
  private handleAudioData(buffer: ArrayBuffer): void {
    // hilog.info(DOMAIN, TAG, `进入语音回调`)
    if (!this.isRecording) return;

    // ★ 重要：底层 buffer 可能会被复用，回调里必须立即复制一份
    const copy: ArrayBuffer = buffer.slice(0);

    // ★ Warm-up 保护期：丢弃启动瞬态噪声帧（AudioCapturer 初始化 pop/click）
    // 这期间只计数，不进 VAD 状态机，不做任何回调
    if (this.warmupRemaining > 0) {
      this.warmupRemaining--;
      return;
    }

    // VAD 检测（RMS 计算是轻量操作，~480 个样本的循环，不会阻塞采集线程）
    const energy = this.computeRmsEnergy(copy);
    const isVoiceActive = energy > this.energyThreshold;

    // 噪声底校准模式：只收集能量样本，不进 VAD 状态机
    if (this.calibrating) {
      this.calibrateSamples.push(energy);
      if (this.calibrateSamples.length >= this.calibrateTarget) {
        this.finishCalibration();
      }
      return;
    }

    this.processVadFrame(copy, isVoiceActive);
  }

  // ============================================================
  // VAD 状态机
  // ============================================================
  private processVadFrame(frame: ArrayBuffer, isActive: boolean): void {
    switch (this.vadState) {
      case VadState.IDLE: {
        // 维护预缓冲（循环覆盖，保留最近 PRE_BUFFER_FRAMES 帧）
        this.preBuffer.push(frame);
        while (this.preBuffer.length > PRE_BUFFER_FRAMES) {
          this.preBuffer.shift();
        }

        if (isActive) {
          this.consecutiveActiveFrames++;
          if (this.consecutiveActiveFrames >= this.speechStartFrames) {
            // 确认开始说话
            this.vadState = VadState.SPEAKING;
            // 把预缓冲作为开头（避免切掉首字）
            this.consecutiveSilentFrames = 0;
            this.asrSessionActive = true;
            this.onSpeechStart();
          }
        } else {
          this.consecutiveActiveFrames = 0;
        }
        break;
      }

      case VadState.SPEAKING: {
        // 结束标志让asr主导
        if (this.asrSessionActive) {
          this.onSpeechFrame(frame);
        } else {
          // ★ session 已被 ASR 关闭（onComplete 触发），重置状态机
          this.finalizeSpeech();
        }
        break;
      }
    }
  }

  // ============================================================
  // 一段语音结束，合并 PCM 并触发回调
  // ============================================================
  private finalizeSpeech(): void {
    // 触发回调（ASR 调用应在异步任务里执行，不阻塞采集线程）
    void this.onSpeechEnd();
    // 重置状态，回到 IDLE 等待下一句话
    this.vadState = VadState.IDLE;
    this.preBuffer = [];
    this.consecutiveActiveFrames = 0;
    this.consecutiveSilentFrames = 0;
  }

  // ============================================================
  // 计算 RMS 能量（16bit PCM）
  // ============================================================
  private computeRmsEnergy(buffer: ArrayBuffer): number {
    const view = new Int16Array(buffer);
    const len = view.length;
    if (len === 0) return 0;

    let sumSquares = 0;
    for (let i = 0; i < len; i++) {
      const sample = view[i];
      sumSquares += sample * sample;
    }
    return Math.sqrt(sumSquares / len);
  }

  // ============================================================
  // 动态校准噪声底
  // 在 start() 之后调用，采集 sampleFrames 帧环境噪声自动调整阈值
  // ============================================================
  async calibrateNoiseFloor(sampleFrames: number = 30): Promise<void> {
    if (!this.isRecording) {
      hilog.warn(DOMAIN, TAG, '[VAD] calibrateNoiseFloor requires recorder running');
      return;
    }

    return new Promise<void>((resolve) => {
      this.calibrating = true;
      this.calibrateSamples = [];
      this.calibrateTarget = sampleFrames;
      this.calibrateResolve = resolve;
    });
  }

  private finishCalibration(): void {
    const samples = this.calibrateSamples;
    const avgNoise = samples.reduce((a, b) => a + b, 0) / samples.length;
    this.energyThreshold = Math.max(ENERGY_THRESHOLD, avgNoise * 3);
    hilog.info(DOMAIN, TAG, `完成声音强度阈值校准：${this.energyThreshold}`)

    this.calibrating = false;
    this.calibrateSamples = [];
    this.calibrateTarget = 0;
    const resolve = this.calibrateResolve;
    this.calibrateResolve = null;
    if (resolve !== null) {
      resolve();
    }
  }

  // ============================================================
  // 回调钩子
  // ============================================================

  /** 一段完整的话录完时触发（PCM buffer + 时长 ms） */
  protected async onSpeechEnd() {
    hilog.info(DOMAIN, TAG, `[VAD]检测到完整人声`)
  }

  /** 检测到开始说话时触发（可用于 UI 提示） */
  protected onSpeechStart(): void {
    hilog.info(DOMAIN, TAG, '[VAD]检测到开始说话');
    for (const preFrame of this.preBuffer) {
      if (this.asrSessionActive) {
        this.asrEngine?.writeAudio(this.sessionId, new Uint8Array(preFrame));
      }
    }
    this.preBuffer = [];
  }

  protected onSpeechFrame(frame: ArrayBuffer): void {
    // hilog.info(DOMAIN, TAG, '[VAD]检测到开始说话');
    if (this.asrSessionActive) {
      this.asrEngine?.writeAudio(this.sessionId, new Uint8Array(frame));
    }
  }
}