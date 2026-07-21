import textToSpeech from '@hms.ai.textToSpeech'
import hilog from '@ohos.hilog';

const TAG: string = 'ttsManager';
const DOMAIN: number = 0xFF00;

export default class ttsManager {
  private ttsEngine: textToSpeech.TextToSpeechEngine | undefined = undefined
  private isSpeaking: boolean = false

  // 初始化tts引擎
  async initTtsEngine() {
    const initParams: textToSpeech.CreateEngineParams = {
      language: 'zh-CN',
      person: 13, // 默认女声
      online: 1   // 离线模式
    };

    let speakListener: textToSpeech.SpeakListener = {
      // 开始播报回调
      onStart(requestId: string, response: textToSpeech.StartResponse) {
        this.isSpeaking = true
        hilog.info(DOMAIN, TAG, `onStart, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 合成完成及播报完成回调
      onComplete(requestId: string, response: textToSpeech.CompleteResponse) {
        this.isSpeaking = false
        hilog.info(DOMAIN, TAG, `onComplete, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 停止播报回调
      onStop(requestId: string, response: textToSpeech.StopResponse) {
        this.isSpeaking = false
        hilog.info(DOMAIN, TAG, `onStop, requestId: ${requestId} response: ${JSON.stringify(response)}`);
      },
      // 返回音频流
      onData(requestId: string, audio: ArrayBuffer, response: textToSpeech.SynthesisResponse) {
        hilog.info(DOMAIN, TAG, `onData, requestId: ${requestId} sequence: ${JSON.stringify(response)} audio: ${JSON.stringify(audio)}`);
      },
      // 错误回调
      onError(requestId: string, errorCode: number, errorMessage: string) {
        this.isSpeaking = false
        hilog.error(DOMAIN, TAG, `onError, requestId: ${requestId} errorCode: ${errorCode} errorMessage: ${errorMessage}`);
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

    if (this.ttsEngine.isBusy()) {
      if (queue === 1) {
        this.ttsEngine.stop()
      }
      hilog.info(DOMAIN, TAG, '当前tts引擎繁忙')
      return
    }

    // 设置播报相关参数
    let extraParam: Record<string, Object> = {"queueMode": queue, "speed": 1.2, "volume": 1, "pitch": 1, "languageContext": 'zh-CN',
      "audioType": "pcm", "soundChannel": 2, "playType": 1 }
    let speakParams: textToSpeech.SpeakParams = {
      requestId: id, // requestId在同一实例内仅能用一次，请勿重复设置
      extraParams: extraParam
    }

    try {
      hilog.info(DOMAIN, TAG, `当前文本：${text}`)
      this.ttsEngine.speak(text, speakParams);
    } catch (err) {
      hilog.error(DOMAIN, TAG, `error code: ${err.code}, message: ${err.message}.`)
    }
  }

  clearTTS() {
    if (this.ttsEngine) {
      this.ttsEngine.shutdown()
      this.ttsEngine = undefined
    }
  }
}

export const TTSManager = new ttsManager();