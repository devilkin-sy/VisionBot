import audio from '@ohos.multimedia.audio'
import speechRecognizer from '@hms.ai.speechRecognizer';
import hilog from '@ohos.hilog';
import promptAction from '@ohos.promptAction';

import { AudioDeviceManager } from './audioDeviceManager'
import SaucAsrController from '../asr/SaucAsrController';

const TAG: string = 'AudioService';
const DOMAIN: number = 0xFF00;

// VAD 参数
const ENERGY_THRESHOLD: number = 1000;        // RMS 能量阈值（16bit PCM，按设备实测调整）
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
  isRecording: boolean = false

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
  // asr云服务
  private sauc: SaucAsrController = new SaucAsrController();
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
  private speechBuffer: ArrayBuffer[] = [];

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
    this.initCloudASR()
    this.initAudioStream()
  }

  private initCloudASR() {
    this.sauc.setResultListener({
      onAsrText: async (text, isFinal) => {
        if (isFinal) {
          // 一句话最终结果
          this.textReady = true
        } else {
          // 实时中间态
          this.resultText = text
        }
      },
      onError: (err) => hilog.error(DOMAIN, TAG, `ASR error: ${err}`),
      onClose: () => hilog.info(DOMAIN, TAG, '云端ASR引擎已关闭')
    });
    hilog.info(DOMAIN, TAG, `云端asr引擎初始化成功`)
  }

  getCurrentText(): string {
    if (this.textReady) {
      this.textReady = false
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

    if (this.isRecording) return
    this.isRecording = true

    // 连接云端asr引擎
    await this.sauc.connect()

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
          this.vadState = VadState.IDLE;
          this.preBuffer = [];
          this.speechBuffer = [];
          hilog.info(DOMAIN, TAG, '录音已开始');
          this.isRecording = true;
        }
      });
      // await this.calibrateNoiseFloor(50)
    }
  }

  async stopRecording() {
    // 结束识别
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
            this.speechBuffer = [];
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
    // hilog.info(DOMAIN, TAG, `当前段声音强度：${energy}`)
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
    // hilog.info(DOMAIN, TAG, `进入有声处理`)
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
        // ★ 累积到 speechBuffer（用于结束时取最后一帧）
        this.speechBuffer.push(frame);

        // ★ 每帧都发送给云端 ASR（isLastFrame=false）
        this.onSpeechFrame(frame);

        // ★ 恢复 silenceEndFrames 检测句尾（不再依赖 ASR onComplete）
        if (!isActive) {
          this.consecutiveSilentFrames++;
          if (this.consecutiveSilentFrames >= this.silenceEndFrames) {
            // 检测到静音尾巴，结束本段
            this.finalizeSpeech();
          }
        } else {
          // ★ session 已被 ASR 关闭（onComplete 触发），重置状态机
          this.consecutiveSilentFrames = 0;
        }
        break;
      }
    }
  }

  // ============================================================
  // 一段语音结束，合并 PCM 并触发回调
  // ============================================================
  private finalizeSpeech(): void {
    // ★ 取最后一帧，用 isLastFrame=true 发送，触发云端 ASR 结束识别
    const lastFrame = this.speechBuffer.length > 0
      ? this.speechBuffer[this.speechBuffer.length - 1]
      : null;

    if (lastFrame) {
      this.onSpeechEnd(lastFrame);
    }

    // 重置状态，回到 IDLE 等待下一句话
    this.vadState = VadState.IDLE;
    this.speechBuffer = [];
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

  /** 一段语音结束，发送最后一帧触发云端 ASR 出结果 */
  protected onSpeechEnd(lastFrame: ArrayBuffer): void {
    hilog.info(DOMAIN, TAG, `[VAD]检测到完整人声，发送结束帧`);
    // ★ 发送最后一帧，isLastFrame=true 触发云端识别结束
    this.sauc?.sendAudio(lastFrame, true);
  }

  /** 检测到开始说话时触发 */
  protected async onSpeechStart() {
    hilog.info(DOMAIN, TAG, '[VAD]检测到开始说话');
    await this.sauc.startSession()
    // ★ 把预缓冲帧发送给云端 ASR（避免切掉首字）
    for (const preFrame of this.preBuffer) {
      this.sauc?.sendAudio(preFrame, false);
    }
    this.preBuffer = [];
  }

  /** 每帧音频发送给云端 ASR */
  protected onSpeechFrame(frame: ArrayBuffer): void {
    // ★ 持续发送音频帧，isLastFrame=false
    this.sauc?.sendAudio(frame, false);
  }
}