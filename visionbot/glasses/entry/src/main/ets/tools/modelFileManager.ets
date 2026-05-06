import fs from '@ohos.file.fs';
import common from '@ohos.app.ability.common';
import hilog from '@ohos.hilog';
import { hasFile } from '../pages/Index';

const TAG: string = 'model file';
const DOMAIN: number = 0xFF00;

export default class modelFileManager {
  private context = getContext(this) as common.UIAbilityContext
  private  sandboxDir: string = this.context.filesDir

  initModelFile(): void {
    let models: Array<string> = [
      '/anchors.csv',
      '/palm_detection_lite.onnx',
      '/hand_landmark_lite.onnx'
    ]
    for (let model of models) {
      this.checkModel(model)
    }
  }

  checkModel(modelPath: string): void {
    if (hasFile(this.sandboxDir+modelPath)) {
      hilog.info(DOMAIN, TAG, `${modelPath}已就绪`)
    } else {
      let fileData = this.context.resourceManager.getRawFileContentSync(`rawfile${modelPath}`)
      let file = fs.openSync(this.sandboxDir+modelPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      fs.writeSync(file.fd, fileData.buffer);
      fs.closeSync(file);
    }
  }
}

export const ModelFileManager = new modelFileManager();