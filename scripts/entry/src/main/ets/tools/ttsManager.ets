import textToSpeech from '@hms.ai.textToSpeech'
import hilog from '@ohos.hilog';

const TAG: string = 'ttsManager';
const DOMAIN: number = 0xFF00;

export default class ttsManager {
  private ttsEngine: textToSpeech.TextToSpeechEngine | undefined = undefined
  private isSpeaking: boolean = false
  private pendingText: string = ''        // 待播报文本
  private pendingId: string = ''          // 待播报 requestId
  private stoppingForNew: boolean = false // 正在为切换而停止

  // 初始化tts引擎
  async initTtsEngine() {
    const initParams: textToSpeech.CreateEngineParams = {
      language: 'zh-CN',
      person: 13, // 默认女声
      online: 1   // 离线模式
    };

    let speakListener: textToSpeech.SpeakListener = {
      // 开始播报回调
      onStart: (requestId: string, response: textToSpeech.StartResponse) => {
        this.isSpeaking = true
        hilog.info(DOMAIN, TAG, `onStart, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 合成完成及播报完成回调
      onComplete: (requestId: string, response: textToSpeech.CompleteResponse) => {
        this.isSpeaking = false
        hilog.info(DOMAIN, TAG, `onComplete, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 停止播报回调
      onStop: (requestId: string, response: textToSpeech.StopResponse) => {
        this.isSpeaking = false
        hilog.info(DOMAIN, TAG, `onStop, requestId: ${requestId} response: ${JSON.stringify(response)}, 当前待播报文本：${this.pendingText}`);
        if (this.stoppingForNew && this.pendingText) {
          this.stoppingForNew = false;
          const text: string = this.pendingText;
          const id: string = this.pendingId;
          this.pendingText = '';
          this.pendingId = '';
          this.doSpeak(text, id);
        }
      },
      // 返回音频流
      onData: (requestId: string, audio: ArrayBuffer, response: textToSpeech.SynthesisResponse) => {
        hilog.info(DOMAIN, TAG, `onData, requestId: ${requestId} sequence: ${JSON.stringify(response)} audio: ${JSON.stringify(audio)}`);
      },
      // 错误回调
      onError: (requestId: string, errorCode: number, errorMessage: string) => {
        this.isSpeaking = false
        hilog.error(DOMAIN, TAG, `onError, requestId: ${requestId} errorCode: ${errorCode} errorMessage: ${errorMessage}`);
        if (this.stoppingForNew && this.pendingText) {
          this.stoppingForNew = false;
          const text: string = this.pendingText;
          const id: string = this.pendingId;
          this.pendingText = '';
          this.pendingId = '';
          this.doSpeak(text, id);
        }
      }
    }

    return new Promise<void>((resolve, reject) => {
      textToSpeech.createEngine(initParams, (err: BusinessError, engine) => {
        if (err) {
          hilog.error(DOMAIN, TAG, `TTS引擎创建失败: ${err.code}`);
          reject(err);
          return;
        }
        this.ttsEngine = engine;
        // 设置回调
        this.ttsEngine.setListener(speakListener)
        hilog.info(DOMAIN, TAG, 'TTS引擎初始化成功');
        resolve();
      });
    });
  }

  /*
   tts流程
   */
  speakChunk(queue: number, text: string, id: string) {
    if (!this.ttsEngine || !text || text.trim().length === 0) {
      return;
    }

    // ★ 引擎忙 → 停止当前播报，保存新文本，等 onStop 后自动播报
    if (this.ttsEngine.isBusy()) {
      // 如果已经有 pending（连续多次调用），用最新的覆盖
      this.pendingText = text;
      this.pendingId = id;

      // 如果还没在停止中，触发停止；如果已经在停止中，等 onStop 即可
      if (!this.stoppingForNew) {
        this.stoppingForNew = true;
        this.ttsEngine.stop();
        hilog.info(DOMAIN, TAG, '停止当前播报，等待 onStop 后播报新文本');
      } else {
        hilog.info(DOMAIN, TAG, '已在停止中，更新待播文本为最新');
      }
      return;
    }
    this.doSpeak(text, id)
  }

  private doSpeak(text: string, id: string) {
    if (!this.ttsEngine) return;

    const extraParam: Record<string, Object> = {
      "queueMode": 1, "speed": 1.2, "volume": 1, "pitch": 1,
      "languageContext": 'zh-CN', "audioType": "pcm",
      "soundChannel": 3, "playType": 1
    };
    const speakParams: textToSpeech.SpeakParams = {
      requestId: id,
      extraParams: extraParam
    };

    try {
      hilog.info(DOMAIN, TAG, `开始播报：${text}`);
      this.ttsEngine.speak(text, speakParams);
    } catch (err) {
      hilog.error(DOMAIN, TAG, `speak error: ${err.code}, ${err.message}`);
    }
  }

  // 增加外部打断功能
  stopImmediately(): void {
    this.pendingText = '';
    this.pendingId = '';
    this.stoppingForNew = false;
    if (this.ttsEngine && this.ttsEngine.isBusy()) {
      this.ttsEngine.stop();
      hilog.info(DOMAIN, TAG, '立即停止 TTS 播报');
    }
  }

  clearTTS() {
    if (this.ttsEngine) {
      this.ttsEngine.shutdown()
      this.ttsEngine = undefined
    }
    this.pendingText = ''
    this.pendingId = ''
    this.stoppingForNew = false
  }
}

export const TTSManager = new ttsManager();