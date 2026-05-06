/**
 * 手部追踪C++库的类型声明
 */

declare namespace handtracking {
  /**
   * 初始化手部追踪模型
   * @param anchorsPath - anchors.csv文件路径
   * @param palmDetectionPath - 手掌检测模型文件路径
   * @param handLandmarkPath - 手部关键点模型文件路径
   * @returns 初始化结果，0表示成功，非0表示失败
   */
  function Init(
    anchorsPath: string,
    palmDetectionPath: string,
    handLandmarkPath: string
  ): number;

  /**
   * 处理图像数据
   * @param imageData - 图像数据，RGB格式的Uint8Array
   * @param width - 图像宽度
   * @param height - 图像高度
   * @param channels - 图像通道数（应为3，表示RGB）
   * @returns 处理结果，返回Uint8Array
   */
  function ProcessImage(
    imageData: Uint8Array,
    width: number,
    height: number,
    channels: number
  ): Uint8Array;

}

export default handtracking;