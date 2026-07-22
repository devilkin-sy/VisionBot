import audio from '@ohos.multimedia.audio'
import speechRecognizer from '@hms.ai.speechRecognizer';
import hilog from '@ohos.hilog';
import promptAction from '@ohos.promptAction';

import { AudioDeviceManager } from './audioDeviceManager'

const TAG: string = 'AudioService';
const DOMAIN: number = 0xFF00;

export default class audioService {
  resultText: string = ''

  private isRecording: boolean = false
  private textReady: boolean = false
  private voiceId: number | null = null;
  private asrEngine: speechRecognizer.SpeechRecognitionEngine | undefined = undefined
  private sessionId: string = 'voice2text' + Date.now()
  private audioParam: speechRecognizer.AudioInfo = {
    audioType: 'pcm',
    sampleRate: 16000,
    soundChannel: 1,
    sampleBit: 16
  }
  private recognizerParams: speechRecognizer.StartParams = {
    sessionId: this.sessionId,
    audioInfo: this.audioParam
  }
  private audioCapturer: audio.AudioCapturer | null = null
  private audioStreamInfo: audio.AudioStreamInfo = {
    samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
    channels: audio.AudioChannel.CHANNEL_1,
    sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
    encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
  }
  private audioCapturerInfo: audio.AudioCapturerInfo = {
    source: audio.SourceType.SOURCE_TYPE_MIC,
    capturerFlags: 0
  }
  private audioCapturerOptions: audio.AudioCapturerOptions = {
    streamInfo: this.audioStreamInfo,
    capturerInfo: this.audioCapturerInfo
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
        this.stopRecording()
        this.textReady = true
        hilog.info(DOMAIN, TAG, `识别完成: ${eventMessage}`)
      },
      onError: (sessionId: string, errorCode: number, errorMessage: string) => {
        this.asrEngine?.finish(this.sessionId)
        hilog.error(DOMAIN, TAG, `识别错误: ${errorCode} - ${errorMessage}`)
        this.asrEngine?.startListening(this.recognizerParams);
        hilog.info(DOMAIN, TAG, `重启asr识别`)
      }
    };

    this.asrEngine.setListener(listener);
  }

  setInputProcess(loopTime: number) {
    this.voiceId = setInterval(() => {
      if (this.textReady) {
        hilog.info(DOMAIN, TAG, '语音输入更新调用')
        // todo: state调用
        // updateInput(this.resultText)
        this.textReady = false
      }
    }, loopTime)
  }

  clearInputProcess() {
    if (this.voiceId) {
      clearInterval(this.voiceId)
      this.voiceId = null
    }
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

  startRecording() {
    if (!this.asrEngine) {
      promptAction.showToast({ message: '引擎未就绪', duration: 2000, bottom: 200})
      return
    }

    if (this.isRecording) return
    this.isRecording = true

    // 开始识别会话
    try {
      hilog.info(DOMAIN, TAG, '录音启动')
      this.asrEngine.startListening(this.recognizerParams);
    } catch (err) {
      hilog.error(DOMAIN, TAG, `启动识别失败: ${err.message}`)
      this.isRecording = false;
      return;
    }

    // 启动采集
    if (this.audioCapturer) {
      // 设置音频数据回调
      this.audioCapturer.on('readData', (buffer: ArrayBuffer) => {
        if (this.isRecording && this.asrEngine) {
          // 将音频数据写入识别引擎\
          // hilog.info(DOMAIN, 'audioTest', '监听到语音输入');
          let uint8Array = new Uint8Array(buffer);
          this.asrEngine.writeAudio(this.sessionId, uint8Array);
        }
      });

      this.audioCapturer.start((err: BusinessError) => {
        if (err) {
          hilog.error(DOMAIN, TAG, '启动录音失败');
          this.isRecording = false;
        } else {
          hilog.info(DOMAIN, TAG, '录音已开始');
        }
      });
    }
  }

  stopRecording() {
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
      if (this.audioCapturer.state.valueOf() === audio.AudioState.STATE_RUNNING) {
        this.audioCapturer.stop((err: BusinessError) => {
          if (!err) {
            hilog.info(DOMAIN, TAG, '录音已停止');
          }
        });
      }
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

  releaseAudioService() {
    if (this.asrEngine) {
      this.asrEngine.shutdown()
      this.asrEngine = undefined
    }
    this.releaseAudioStream()
  }
}

export const AudioService = new audioService();