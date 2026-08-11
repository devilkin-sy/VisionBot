import common from '@ohos.app.ability.common'
import hilog from '@ohos.hilog'
import fs from '@ohos.file.fs'
import { LlamaEngine } from '../engine/LlamaEngine'
import { LlamaState } from '../engine/LlamaState'
import { findModelById, AVAILABLE_MODELS, ModelInfo } from '../engine/ModelInfo'
import { deleteSelectedModelFiles } from '../utils/DownloadManager'

const TAG: string = 'ModelManager'
const DOMAIN: number = 0xFF00

@CustomDialog
export default struct ModelManager {
  controller: CustomDialogController
  private context: common.Context = getContext(this) as common.Context

  @State modelExists: boolean = false
  @State downloadProgress: string = '未开始'
  @State isDownloading: boolean = false
  @State isLoading: boolean = false
  @State engineState: string = '未初始化'
  @State selectedModelId: string = 'minicpm-v-4_6-instruct'
  @State modelSizeText: string = ''

  aboutToAppear() {
    this.checkModelExists()
  }

  private checkModelExists() {
    this.modelExists = LlamaEngine.modelsExist(this.context)
    hilog.info(DOMAIN, TAG, `模型存在: ${this.modelExists}`)
    if (this.modelExists) {
      this.updateModelSizeText()
    } else {
      this.modelSizeText = ''
    }
  }

  private updateModelSizeText() {
    try {
      const modelPath = LlamaEngine.modelPath(this.context)
      let totalSize = 0
      if (fs.accessSync(modelPath)) {
        totalSize += fs.statSync(modelPath).size
      }
      const mmprojPath = LlamaEngine.mmprojPath(this.context)
      if (mmprojPath && fs.accessSync(mmprojPath)) {
        totalSize += fs.statSync(mmprojPath).size
      }
      const mb = Math.floor(totalSize / (1024 * 1024))
      this.modelSizeText = `${mb} MB`
    } catch (e) {
      this.modelSizeText = ''
    }
  }

  build() {
    Column() {
      Text('端侧模型管理')
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 20 })

      // 模型选择
      Text('选择模型:')
        .fontSize(14)
        .fontColor('#666')
        .align(Alignment.Start)
        .width('100%')

      ForEach(AVAILABLE_MODELS, (model: ModelInfo) => {
        Row() {
          Radio({ value: model.id, group: 'model' })
            .checked(this.selectedModelId === model.id)
            .onChange((checked: boolean) => {
              if (checked) {
                this.selectedModelId = model.id
                // 同步到 preferences，使 LlamaEngine.modelsExist 检查正确的模型
                LlamaEngine.setSelectedModel(this.context, model.id).then(() => {
                  this.checkModelExists()
                })
              }
            })
          Text(model.displayName)
            .fontSize(14)
            .margin({ left: 8 })
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
      }, (model: ModelInfo) => model.id)

      Divider().margin({ top: 10, bottom: 10 })

      // 模型状态
      Row() {
        Text('模型文件:').fontSize(14)
        Text(this.modelExists ? '已下载' : '未下载')
          .fontSize(14)
          .fontColor(this.modelExists ? '#4CAF50' : '#F44336')
          .margin({ left: 8 })
        if (this.modelSizeText) {
          Text(`(${this.modelSizeText})`)
            .fontSize(12)
            .fontColor('#999')
            .margin({ left: 4 })
        }
      }
      .width('100%')

      Row() {
        Text('引擎状态:').fontSize(14)
        Text(this.engineState)
          .fontSize(14)
          .fontColor('#666')
          .margin({ left: 8, right: 8 })
      }
      .width('100%')
      .margin({ top: 8 })

      if (this.isDownloading) {
        Column() {
          Text(this.downloadProgress)
            .fontSize(13)
            .fontColor('#FF9800')
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .width('100%')
        .margin({ top: 8 })
      }

      // 下载按钮
      Button(this.modelExists ? '重新下载' : '下载模型')
        .width('100%')
        .height(44)
        .margin({ top: 16 })
        .enabled(!this.isDownloading && !this.isLoading)
        .backgroundColor('#2196F3')
        .onClick(() => {
          this.downloadModel()
        })

      // 删除按钮（仅在模型已下载时显示）
      if (this.modelExists && !this.isDownloading) {
        Button('删除模型')
          .width('100%')
          .height(44)
          .margin({ top: 8 })
          .enabled(!this.isLoading)
          .backgroundColor('#F44336')
          .onClick(() => {
            this.deleteModel()
          })
      }

      // 加载按钮
      Button('加载模型')
        .width('100%')
        .height(44)
        .margin({ top: 8 })
        .enabled(this.modelExists && !this.isLoading && !this.isDownloading)
        .backgroundColor('#4CAF50')
        .onClick(() => {
          this.loadModel()
        })

      // 关闭按钮
      Button('关闭')
        .width('100%')
        .height(44)
        .margin({ top: 8 })
        .backgroundColor('#9E9E9E')
        .onClick(() => {
          this.controller.close()
        })
    }
    .width('90%')
    .padding(24)
    .backgroundColor(Color.White)
    .borderRadius(16)
  }

  private async downloadModel() {
    this.isDownloading = true
    this.downloadProgress = '开始下载...'
    try {
      await LlamaEngine.setSelectedModel(this.context, this.selectedModelId)
      await LlamaEngine.downloadModels(this.context, (msg: string) => {
        this.downloadProgress = msg
      })
      this.downloadProgress = '下载完成'
      this.checkModelExists()
    } catch (e) {
      hilog.error(DOMAIN, TAG, `下载失败: ${e}`)
      this.downloadProgress = `下载失败: ${e}`
    } finally {
      this.isDownloading = false
    }
  }

  private async deleteModel() {
    try {
      await LlamaEngine.setSelectedModel(this.context, this.selectedModelId)
      const deleted = await deleteSelectedModelFiles(this.context)
      if (deleted) {
        this.engineState = '未初始化'
      }
      this.checkModelExists()
    } catch (e) {
      hilog.error(DOMAIN, TAG, `删除失败: ${e}`)
    }
  }

  private async loadModel() {
    this.isLoading = true
    this.engineState = '加载中...'
    try {
      const engine = LlamaEngine.getInstance(this.context as common.UIAbilityContext)
      engine.addListener((s: LlamaState) => {
        this.engineState = s.name
      })

      const modelPath = LlamaEngine.modelPath(this.context)
      const mmprojPath = LlamaEngine.mmprojPath(this.context)
      await engine.loadModel(modelPath, mmprojPath)
      this.engineState = engine.getState().name
    } catch (e) {
      hilog.error(DOMAIN, TAG, `加载失败: ${e}`)
      this.engineState = `加载失败: ${e}`
    } finally {
      this.isLoading = false
    }
  }
}
