import common from '@ohos.app.ability.common';
import hilog from '@ohos.hilog';
import fs from '@ohos.file.fs';
import image from '@ohos.multimedia.image';
import { hasFile } from '../pages/Index';

const TAG: string = 'transFileManager';
const DOMAIN: number = 0xFF00;

export interface IStateGetter {
  getInTask: () => boolean
}

interface ImageInfo {
  path: string
  mime?: string
}

interface MessageOut {
  id: string
  task: string
  content?: string
  images?: ImageInfo[]
  timestamp: number
}

export class transFileManager {
  private context = getContext(this) as common.UIAbilityContext
  private messageFileDir: string = `${this.context.filesDir}/in/`
  private stateGetter: IStateGetter;
  private curId: number = Date.now()

  constructor(stateGetter: IStateGetter) {
    this.stateGetter = stateGetter;
  }

  /*
   跨app/设备间通信
   */
  async savePixelMapAsJpg(pixelMap: image.PixelMap): Promise<string> {
    const imagePacker = image.createImagePacker(); // 创建编码器
    const packOpts: image.PackingOption = {
      format: 'image/jpeg', // 指定JPG格式
      quality: 75,          // 压缩质量（1-100）
      desiredDynamicRange: image.PackingDynamicRange.AUTO // HDR自适应
    };
    const fileName = `res_img_${Date.now()}.jpg`
    const filePath = `${this.context.filesDir}/assets/${fileName}`
    try {
      if (hasFile(filePath)) {
        fs.unlinkSync(filePath)
        hilog.info(DOMAIN, TAG, '原文件已删除');
      }
      // Step 1: 将PixelMap编码为ArrayBuffer
      const jpgData: ArrayBuffer = await imagePacker.packToData(pixelMap, packOpts);

      // Step 2: 创建/覆盖目标文件
      const file = await fs.open(filePath,
        fs.OpenMode.CREATE | fs.OpenMode.TRUNC | fs.OpenMode.READ_WRITE
      );
      // Step 3: 写入数据并关闭文件
      await fs.write(file.fd, jpgData);
      await fs.close(file);
      hilog.info(DOMAIN, TAG, 'JPG文件保存成功');
      return fileName
    } catch (error) {
      const err = error as BusinessError;
      hilog.error(DOMAIN, TAG, `保存失败！错误码: ${err.code}, 原因: ${err.message}`);
      return ''
    }
  }

  async saveMessageOut(chatMessage: string, imgNameList: string[], task: string) {
    try {
      const timeStamp = Date.now()
      if (!this.stateGetter.getInTask()) {
        this.curId = Date.now()
      }
      const msg2save: MessageOut = {
        id: `task_${task}_${this.curId}`,
        task: task,
        content: chatMessage,
        timestamp: timeStamp
      }

      let imgInfoList: ImageInfo[] = []
      for (const imgName of imgNameList) {
        const imgInfo: ImageInfo = {
          path: imgName,
          mime: 'image/jpeg'
        }
        imgInfoList.push(imgInfo)
      }
      msg2save.images = imgInfoList

      // 保存message_out.json
      const outputContent = JSON.stringify([msg2save])
      const messageFile = `${this.messageFileDir}message_in_${timeStamp}.json`
      if (hasFile(messageFile)) {
        fs.unlinkSync(messageFile)
      }
      let outFile = fs.openSync(messageFile, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE)
      fs.writeSync(outFile.fd, outputContent)
      fs.closeSync(outFile)
    } catch (error) {
      console.error('Failed to save message_out.json:', error)
    }
  }

  clearFolder(folderPath: string) {
    try {
      // 1. 检查文件夹是否存在
      if (!fs.accessSync(folderPath)) {
        console.info(`Folder does not exist: ${folderPath}`);
        return;
      }

      // 2. 获取文件夹下的所有条目（文件和子文件夹名）
      const items: string[] = fs.listFileSync(folderPath);

      // 3. 遍历删除每个文件（假设只有文件，没有文件夹）
      for (const item of items) {
        const itemPath = `${folderPath}/${item}`;
        fs.unlinkSync(itemPath);
        console.info(`All files deleted from folder: ${folderPath}`);
      }
    } catch (err) {
      const error = err as BusinessError;
      console.error(`Failed to delete files: ${error.message}`);
    }
  }

  private initFolder(folderPath: string) {
    if (!fs.accessSync(folderPath)) {
      fs.mkdirSync(folderPath); // 创建文件夹
    }
    this.clearFolder(folderPath)
  }

  initAllFolder() {
    this.initFolder(`${this.context.filesDir}/assets`)
    this.initFolder(`${this.context.filesDir}/in`)
    this.initFolder(`${this.context.filesDir}/out`)
  }
}