import router from '@ohos.router'
import fs from '@ohos.file.fs'
import util from '@ohos.util'
import common from '@ohos.app.ability.common'

// 定义设置项数据模型
interface SettingsEntry {
  id: string
  name: string
  apiKey: string
  apiBase: string
  model: string
  useResponseAPI: boolean
  enableThinking: boolean
  isDefault: boolean
}
@Preview
@Entry
@Component
struct Settings {
  @State settingsEntries: SettingsEntry[] = []
  @State currentEntry: SettingsEntry = this.createDefaultEntry()
  @State showEditDialog: boolean = false
  @State isEditing: boolean = false // true为编辑现有条目，false为添加新条目
  @State editingEntry: SettingsEntry = this.createDefaultEntry()
  private context = getContext(this) as common.UIAbilityContext;

  aboutToAppear() {
    this.loadSettings()
  }

  // 获取配置文件路径
  private getSettingsFilePath(): string {
    // 直接使用固定路径，避免globalThis问题
    // return '/data/storage/el2/base/haps/entry/settings.json'
    return `${this.context.filesDir}/settings.json`
  }

  // 从应用沙箱加载设置
  private loadSettings(): void {
    try {
      const filePath = this.getSettingsFilePath()
      console.log('Loading settings from:', filePath)
      
      try {
        // 检查文件是否存在
        fs.accessSync(filePath)
        
        // 使用readText方法直接读取文本文件
        const entriesJson = fs.readTextSync(filePath)
        this.settingsEntries = JSON.parse(entriesJson)
        console.log('Loaded settings entries:', this.settingsEntries)
      } catch (readError) {
        // 文件不存在或读取失败，创建默认配置
        console.log('Settings file not found or read error, creating default')
        const defaultEntry = this.createDefaultEntry()
        this.settingsEntries = [defaultEntry]
        this.saveSettings()
      }
      
      // 如果没有默认项，设置第一个为默认
      if (this.settingsEntries.length > 0 && !this.settingsEntries.some(e => e.isDefault)) {
        this.settingsEntries[0].isDefault = true
        this.saveSettings()
      }
      
      this.currentEntry = this.getDefaultEntry()
    } catch (error) {
      console.error('Failed to load settings:', error)
      // 加载失败时使用默认配置
      const defaultEntry = this.createDefaultEntry()
      this.settingsEntries = [defaultEntry]
      this.saveSettings()
    }
  }

  // 保存设置到应用沙箱
  private saveSettings(): void {
    try {
      const filePath = this.getSettingsFilePath()
      const content = JSON.stringify(this.settingsEntries)
      
      // 先检查文件是否存在，如果存在则删除
      try {
        fs.accessSync(filePath)
        fs.unlinkSync(filePath)
      } catch (e) {
        // 文件不存在，直接创建
      }
      
      // 创建新文件并写入内容
      let file = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE)
      fs.writeSync(file.fd, content)
      fs.closeSync(file)
      
      console.log('Settings saved to:', filePath)
    } catch (error) {
      console.error('Failed to save settings:', error)
    }
  }

  // 获取默认设置项
  private getDefaultEntry(): SettingsEntry {
    const defaultEntry = this.settingsEntries.find(e => e.isDefault)
    return defaultEntry || this.createDefaultEntry()
  }

  // 创建默认设置项
  private createDefaultEntry(): SettingsEntry {
    return {
      id: Date.now().toString(),
      name: '默认配置',
      apiKey: '',
      apiBase: 'https://ark.cn-beijing.volces.com/api/v3',
      model: '',
      useResponseAPI: true,
      enableThinking: true,
      isDefault: true
    }
  }

  // 打开编辑弹窗
  private openEditDialog(entry?: SettingsEntry): void {
    if (entry) {
      // 编辑现有条目
      this.isEditing = true
      this.editingEntry = JSON.parse(JSON.stringify(entry)) // 深拷贝
    } else {
      // 添加新条目
      this.isEditing = false
      this.editingEntry = this.createDefaultEntry()
    }
    this.showEditDialog = true
  }

  // 保存编辑的条目
  private saveEditedEntry(): void {
    if (!this.editingEntry.name.trim()) return
    
    if (this.isEditing) {
      // 更新现有条目
      const index = this.settingsEntries.findIndex(e => e.id === this.editingEntry.id)
      if (index !== -1) {
        this.settingsEntries[index] = this.editingEntry
      }
    } else {
      // 添加新条目
      this.editingEntry.id = Date.now().toString()
      this.editingEntry.isDefault = this.settingsEntries.length === 0
      this.settingsEntries.push(this.editingEntry)
    }
    
    this.saveSettings()
    this.showEditDialog = false
    
    // 更新当前选中的条目
    this.currentEntry = this.editingEntry
  }

  // 设置为默认项
  private setAsDefault(index: number): void {
    this.settingsEntries.forEach((entry, i) => {
      entry.isDefault = i === index
    })
    this.currentEntry = this.settingsEntries[index]
    this.saveSettings()
  }

  build() {
    Column() {
      // 标题栏
      Row() {
        Button('返回', { buttonStyle: ButtonStyleMode.NORMAL })
          .onClick(() => {
            router.back()
          })
        Text('设置管理')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Button('+ 添加')
          .onClick(()=>{
            animateTo({duration:200}, () => {
            this.openEditDialog()
          })
      })
      }
      .width('100%')
      .padding(16)
      .backgroundColor('#FFFFFF')

      // 设置项列表
      List() {
        ForEach(this.settingsEntries, (entry: SettingsEntry, index: number) => {
          ListItem() {
            Column() {
              Row() {
                Column() {
                  Text(entry.name)
                    .fontSize(16)
                    // .fontWeight(FontWeight.Bold)
                    // .fontWeight(entry.isDefault ? FontWeight.Bold : FontWeight.Normal)
                  Text(entry.apiBase)
                    .fontSize(12)
                    .padding({top: 3})
                    .fontColor('#999999')
                }
                .layoutWeight(1)

                Radio({
                      value: 'settings',
                      group: 'settings'})
                  .checked(entry.isDefault)
                  .onChange(async () => {
                    await this.setAsDefault(index)
                  })
              }
              .width('100%')
              .padding(16)
            }
            .onClick(() => {
              animateTo({ duration: 200 }, () => {
                this.openEditDialog(entry)
              })
            })
            .backgroundColor('#FFFFFF')
            .borderRadius(8)
            .margin(8)
          }
        })
      }
      .layoutWeight(1)
      .padding(16)
      .backgroundColor('#F5F5F5')

      // 编辑弹窗 - 改进为类似系统对话框的效果
      if (this.showEditDialog) {
        // 全屏容器
        Stack() {
          // 半透明背景
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('#52000000')
            .onClick(() => {
              // 点击背景关闭弹窗
              animateTo({duration:200}, () => {
                this.showEditDialog = false
              })
            })

          // 弹窗内容 - 居中显示，带圆角和阴影
          Column() {
            // 弹窗主体容器
            Column() {
              // 弹窗标题
              Stack() {
                Text(this.isEditing ? '编辑配置' : '添加新配置')
                  .fontSize(18)
                  .fontWeight(FontWeight.Bold)
                  .layoutWeight(1)
                  .textAlign(TextAlign.Center)
                Button('×')
                  .fontSize(28)
                  .fontColor('#64000000')
                  .backgroundColor('#00ffffff')
                  .offset({x:125})
                  .onClick(() =>{
                    animateTo({duration:200}, () => {
                      this.showEditDialog = false
                    })
                  })
              }
              .width('100%')
              .padding(16)
              .backgroundColor('#FFFFFF')
              .borderRadius({ topLeft: 16, topRight: 16 })

              // 表单内容区域
              Scroll() {
                Column() {
                  TextInput({ text: this.editingEntry.name, placeholder: '配置名称' })
                    .width('90%')
                    .height(48)
                    .margin({ bottom: 8, top: 16 })
                    .backgroundColor('#F5F5F5')
                    .borderRadius(8)
                    .padding({ left: 12 })
                    .onChange((value: string) => {
                      this.editingEntry.name = value
                    })

                  TextInput({ text: this.editingEntry.apiKey, placeholder: 'API密钥' })
                    .type(InputType.Password)
                    .width('90%')
                    .height(48)
                    .margin({ bottom: 8 })
                    .backgroundColor('#F5F5F5')
                    .borderRadius(8)
                    .padding({ left: 12 })
                    .onChange((value: string) => {
                      this.editingEntry.apiKey = value
                    })

                  TextInput({ text: this.editingEntry.apiBase, placeholder: 'API基础地址' })
                    .width('90%')
                    .height(48)
                    .margin({ bottom: 8 })
                    .backgroundColor('#F5F5F5')
                    .borderRadius(8)
                    .padding({ left: 12 })
                    .onChange((value: string) => {
                      this.editingEntry.apiBase = value
                    })

                  TextInput({ text: this.editingEntry.model, placeholder: '模型名称' })
                    .width('90%')
                    .height(48)
                    .margin({ bottom: 16 })
                    .backgroundColor('#F5F5F5')
                    .borderRadius(8)
                    .padding({ left: 12 })
                    .onChange((value: string) => {
                      this.editingEntry.model = value
                    })

                  Row() {
                    Text('API类型')
                      .width(80)
                      .fontSize(14)
                    Radio({ value: 'response', group: 'apiType' })
                      .checked(this.editingEntry.useResponseAPI)
                      .onChange((isChecked: boolean) => {
                        if (isChecked) {
                          this.editingEntry.useResponseAPI = true
                        }
                      })
                    Text('Responses API')
                      .margin({ left: 8, right: 16 })
                      .fontSize(14)
                    Radio({ value: 'chat', group: 'apiType' })
                      .checked(!this.editingEntry.useResponseAPI)
                      .onChange((isChecked: boolean) => {
                        if (isChecked) {
                          this.editingEntry.useResponseAPI = false
                        }
                      })
                    Text('Chat API')
                      .margin({ left: 8 })
                      .fontSize(14)
                  }
                  .width('90%')
                  .margin({ bottom: 16 })

                  Row() {
                    Text('Thinking')
                      .width(80)
                      .fontSize(14)
                    Toggle({
                      type: ToggleType.Switch,
                      isOn: this.editingEntry.enableThinking
                    })
                    .onChange((isOn: boolean) => {
                      this.editingEntry.enableThinking = isOn
                    })
                  }
                  .width('90%')
                  .margin({ bottom: 24 })

                  Button('保存')
                    .width('90%')
                    .height(48)
                    .type(ButtonType.Capsule)
                    .backgroundColor('#007DFF')
                    .onClick(() => {
                      this.saveEditedEntry()
                    })
                }
                .padding({ bottom: 24 })
              }
              .backgroundColor('#FFFFFF')
              .borderRadius({ bottomLeft: 16, bottomRight: 16 })
              .width('100%')
            }
            // 弹窗样式
            .width('90%')
            .shadow({
              color: '#00000020',
              offsetX: 0,
              offsetY: 4,
              radius: 12
            })
            .onClick(() => {
              // 点击弹窗内容不关闭弹窗
            })
          }
          // 居中显示
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .width('100%')
          .height('100%')
        }
        .width('100%')
        .height('100%')
        .position({ x: 0, y: 0 })
        .zIndex(10)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F5F5')
  }
}