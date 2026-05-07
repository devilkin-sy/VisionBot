# VisionBot：鸿蒙智能体系的第一视觉入口

<p align="center">
    <img alt="visionbot-logo" src="assets/logo.png" width="500">
</p>

本仓库用于孵化 **VisionBot**：鸿蒙社区第一个面向智能眼镜、原生适配第一人称视觉场景的智能体。

目前，鸿蒙手机上已有一些通用智能体，例如小艺。它们虽然已经支持第一人称视角下的视听觉输入，但从交互框架上看，本质上仍然更接近一个聊天机器人。
聊天式智能体通常依赖“你一句、我一句”的持续对话，通过用户不断发起指令、补充信息、确认结果来推动任务完成。
这种服务模式在手机上是自然的，但迁移到眼镜场景中，就会显得有些别扭：无论是通过语音还是按键反复触发交互，都会给用户带来**额外的认知和使用负担**，甚至可能**打扰场景中的其他人**。

与传统通用智能体相比，**VisionBot 的核心差异在于：它提供的是持续服务**：一次触发之后，持续感知、分析并执行任务。
例如在“找物”场景中，用户只需按键触发并说一句“帮我找到水杯”，之后便可以像往常一样在房间、办公室或会场中走动。
VisionBot 会在后台安静地分析持续记录的第一视角信息，直到发现目标并通知用户。
再比如在“健身”场景中，用户按键触发并说一句“陪我一起健身”后，就可以直接开始训练计划。
训练过程中，用户可以随时询问 VisionBot：“我这个动作还有几组？”“下一个动作是什么？”
要实现这样的体验，不仅需要重新思考智能体的交互设计，也需要针对智能眼镜有限的计算资源、严格的功耗约束和实时性需求，进行专门的系统设计与优化——这正是 VisionBot 技术竞争力所在。

持续感知能力也进一步带来了 VisionBot 在**主动服务**上的优势。
传统手机智能体如果具备常驻后台能力，也可以基于用户的历史偏好、日程安排或使用习惯，主动提供信息或执行计划。
但这类主动服务通常依赖对用户行为动态的理解，而如上所述，传统聊天式智能体并不天然适合持续感知、持续分析和持续陪伴。

此外，VisionBot 还具备额外的**隐私保护**优势。由于它运行在智能眼镜这一近端设备上，部分轻量级任务可以直接利用眼镜本地资源完成闭环，而不必全部分发到云端，甚至不必落到手机上。
这使得 VisionBot 在实时性、可用性和隐私保护之间，具备更灵活的设计空间。

> **开发态说明**：受当前开发条件限制，VisionBot 暂时无法直接在眼镜端开发和运行。因此，本项目现阶段会以手机 App 的形式模拟 VisionBot 的眼镜端能力。相应地，原本面向眼镜与手机之间的跨设备通信和同步机制，也会在开发态中暂时替换为跨应用通信和同步机制。

## 1. 部署示例

本仓库核心代码的架构如下：

```
Repo Root
｜---- visionbot    # Core implementation
    |---- glasses   # Glasses-end runtime
    |---- phone     # Phone-end runtime
    |---- comm      # Glass-phone communication
```

在下载并安装 DevEco 完成、且电脑连接好华为手机的基础上，可以尝试以下步骤，使用 VisionBot 的**找物**功能。

<p align="center">
    <img alt="demo-lostandfound" src="assets/lostandfound.png" width="600">
</p>

### 1.1 找物：无眼镜运行

在没有眼镜的情况下，VisionBot 将自动使用手机的摄像头、麦克风和扬声器。这个模式可供 debug。

#### 1.1.1 部署眼镜端 Runtime

使用 DevEco 独立地打开文件夹`visionbot/glasses`，它本身是一个 arkTS 工程。
更新签名信息后，编译和运行即可。
最终，手机上应该可以看到一个名为”指尖检测“的应用打开了，界面如下图A。

#### 1.1.2 部署手机端 Runtime

使用 DevEco 独立地打开文件夹`visionbot/phone`，它本身也是一个 arkTS 工程。
类似地，更新签名信息后，编译和运行即可。
成功后，手机上应该可以看到一个名为”label“的应用打开了，界面如下图B。

#### 1.1.3 部署通信后台程序

**第一次部署**

```bash
cd assets/comm
```

如果你的电脑是 Windows：

```bash
# 先确保能够跑命令 hdc
build_and_push.bat
hdc shell "nohup /data/local/tmp/file_sync_svc > /data/local/tmp/file_sync.log 2>&1 &"
```

如果你的电脑是 Mac：

```bash
# 先确保能够跑命令 hdc——一般是设置命令行里的 PATH 环境变量
# 示例命令（请根据你的具体情况更改）
# export TOOLCHAINS_PATH=/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains
# export PATH=$TOOLCHAINS_PATH:$PATH

# 然后设置如下环境变量，附上示例命令（请根据你的具体情况更改）
# export OHOS_NDK="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native"
# export CMAKE_PATH="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native/build-tools/cmake/bin/cmake"
# export NINJA_PATH="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native/build-tools/cmake/bin/ninja"

chmod +x build_and_push.sh
./build_and_push.sh
hdc shell "nohup /data/local/tmp/file_sync_svc > /data/local/tmp/file_sync.log 2>&1 &"
```

**后续部署**

之后每次重启手机，都只需要运行下列命令即可：

```bash
hdc shell "nohup /data/local/tmp/file_sync_svc > /data/local/tmp/file_sync.log 2>&1 &"
```

#### 1.1.4 开始找物

眼镜端 runtime 天然需要跑在前台与用户交互。
然而，受制于当前调用云端大模型 API 的实现，手机端 runtime 也需要跑在前台（否则调用会被阻塞或者延迟，导致不可用）。
对此，目前的权宜之计是分屏运行眼镜端 runtime 和手机端 runtime。

具体地：
1. 打开眼镜端 runtime，按住应用页面慢慢上滑直至左上角出现分屏图标，随后将页面滑至左上角；
2. 打开手机端 runtime，此时将自然切换成二分屏的界面，如下图C；
3. 按住手机端 runtime 部分并向屏幕边缘滑动，使手机端 runtime 进入悬浮窗模式（可进一步缩放悬浮窗至合理大小以不遮挡眼镜端 runtime 的主要内容，但注意不能最小化到不可见，否则手机端 runtime 会进入后台模式），如下图D。
4. 点击眼镜端 runtime 的“开始监听”按钮，随后说话如“找到手表”。

期待现象（眼镜端 runtime）：

* “输入文本框”正确显示语音转文字后的用户请求；
* 摄像头的画面每3秒会被捕获和处理一次；期间用户可以四处移动。
* 当摄像头某一帧拍摄到所找寻的物品时，输出文本将在一定时间内给出物品所在位置的具体描述，并用语音在扬声器播报该文本。

<p align="center">
    <img alt="demo-screenshot" src="assets/screenshot.jpg" width="1000">
</p>

### 1.2 找物：有眼镜运行

在当前的编程设计中，只要手机连接了眼镜，眼镜端 runtime 的视觉和语音输入自然是眼镜的摄像头和麦克风，同时语音输出自动会是眼镜的扬声器，无需额外动作。

不过实际效果是，眼镜端 runtime 暂时还没办法直接拉起眼镜摄像头。
一方面，VisionBot 团队会持续定位和跟踪这个问题；
另一方面，我们暂时找到了绕过这个 bug 的方法：先进入小艺看世界，利用它确定性地拉起眼镜摄像头（但有时候小艺看世界会因“眼镜温度过高”而暂时无法拉起，demo 需要注意不要连续使用太久）。

具体地：
1. 进入手机的设置，在“声音与振动”里将小艺完全静音，如下图G（不做这一步的话，因为小艺看世界将同时和 VisionBot 在前台，它们的语音输出将会混在一起、影响体验）；
2. 确保眼镜正常配对并连接到手机（可以通过拍照检查连接情况：单击右镜腿按键拍照，看看是否能够听到快门声、以及华为眼镜 app 是否能够识别到新的待导入的照片）；
3. 长按左镜腿按键进入小艺看世界，成功时手机屏幕右上角应该会出现眼镜视角的实时视频画面，如下图F；
4. 最后，再打开眼镜端 runtime 及进行 1.1.4 的其余流程，大致如下图G和H。

<p align="center">
    <img alt="demo-screenshot" src="assets/screenshot_2.jpg" width="1000">
</p>