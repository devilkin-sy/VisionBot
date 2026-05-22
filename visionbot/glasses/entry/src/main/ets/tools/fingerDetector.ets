import handtracking from 'libhandtracking.so';
import hilog from '@ohos.hilog';
import common from '@ohos.app.ability.common';
import image from '@ohos.multimedia.image';

const TAG: string = 'fingerDetector';
const DOMAIN: number = 0xFF00;

export default class fingerDetector {
  private resPixelMap: PixelMap | null = null

  // 初始化手部追踪模型
  initHandTracking(): void {
    try {
      hilog.info(DOMAIN, TAG, '开始初始化手部追踪模型...');

      const context = getContext(this) as common.UIAbilityContext;

      const modelDir: string = context.filesDir;
      hilog.info(DOMAIN, TAG, `sandbox dir: ${modelDir}`)
      const anchorsPath: string = modelDir+'/anchors.csv';
      const palmDetectionPath: string = modelDir+'/palm_detection_lite.onnx';
      const handLandmarkPath: string = modelDir+'/hand_landmark_lite.onnx';

      // 初始化模型
      const result: number = handtracking.Init(
        anchorsPath,
        palmDetectionPath,
        handLandmarkPath
      );

      if (result === 0) {
        hilog.info(DOMAIN, TAG, '手部追踪模型初始化成功');
      } else {
        hilog.error(DOMAIN, TAG, `手部追踪模型初始化失败,错误码: ${result}`);
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `初始化过程中发生错误: ${error}`);
    }
  }

  /*
   相机与图像处理
  */
  async processImage(pixelMap: image.PixelMap, inputWidth: number, inputHeight: number): Promise<void> {
    try {
      // 获取图像的实际尺寸（可能因为 desiredSize 而改变）
      const actualInfo = await pixelMap.getImageInfo();
      const width = actualInfo.size.width;
      const height = actualInfo.size.height;

      const buffer: ArrayBuffer = new ArrayBuffer(pixelMap.getPixelBytesNumber());
      await pixelMap.readPixelsToBuffer(buffer);
      const rgbaData = new Uint8Array(buffer);

      let imageData: Uint8Array;
      const totalPixels = width * height;
      imageData = new Uint8Array(totalPixels * 3);

      for (let i = 0; i < totalPixels; i++) {
        const rgbaIndex = i * 4;
        const rgbIndex = i * 3;

        imageData[rgbIndex] = rgbaData[rgbaIndex];      // R
        imageData[rgbIndex + 1] = rgbaData[rgbaIndex + 1]; // G
        imageData[rgbIndex + 2] = rgbaData[rgbaIndex + 2]; // B
        // 跳过Alpha通道
      }

      pixelMap.release();

      // 调用C++库处理图片
      const resultData: Uint8Array = handtracking.ProcessImage(
        imageData,
        inputWidth,
        inputHeight,
        3  // RGB channels
      );
      hilog.info(DOMAIN, TAG, `处理结果数据大小: ${resultData.byteLength}`)

      // 判断结果是否有截图
      let isCut: boolean = false
      let resPixelMap: PixelMap
      if (resultData.length === inputWidth*inputHeight*3) {
        resPixelMap = await this.convertRGBtoRGBA(resultData, inputWidth, inputHeight)
      } else {
        isCut = true
        let crop_size: number = Math.floor(Math.min(inputWidth, inputHeight) * 0.25)
        resPixelMap = await this.convertRGBtoRGBA(resultData, crop_size, crop_size)
      }

      this.resPixelMap = resPixelMap;

      // const imgName = await this.savePixelMapAsJpg(this.resPixelMap)
      // if (this.inTask) {
      //   await this.saveMessageOut('', imgName)
      // } else {
      //   await this.saveMessageOut(this.inputText, imgName)
      //   this.inTask = true
      // }
    } catch (error) {
      hilog.error(DOMAIN, TAG, `处理失败: ${(error as Error).message}}`)
    }
  }

  private async convertRGBtoRGBA(rgbData: Uint8Array, targetWidth: number, targetHeight: number): Promise<image.PixelMap> {
    // 创建 RGBA 数据：RGB + Alpha 通道
    const rgbaData = new Uint8Array(targetWidth * targetHeight * 4);

    for (let i = 0, j = 0; i < rgbData.length; i += 3, j += 4) {
      rgbaData[j] = rgbData[i];       // R
      rgbaData[j + 1] = rgbData[i + 1]; // G
      rgbaData[j + 2] = rgbData[i + 2]; // B
      rgbaData[j + 3] = 255;           // A (完全不透明)
    }

    const imageSourceOptions: image.InitializationOptions = {
      alphaType: image.AlphaType.UNPREMUL,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true,
      scaleMode: image.ScaleMode.FIT_TARGET_SIZE,
      size: { width: targetWidth, height: targetHeight }
    };

    return await image.createPixelMap(rgbaData.buffer, imageSourceOptions);
  }

}

export const FingerDetector = new fingerDetector();