# oh-claw
local GUI agent running on HarmonyOS, including foreground chat mode & background service mode for VisionBot

<img src="assets/screenshot_20260604_100532_com.example.oh_claw.jpg" width="300" />   <img src="assets/screenshot_20260604_100426_com.example.oh_claw.jpg" width="300" />

### 1. APP build
create signingConfigs in build-profile.json5

### 2. API model configuration
configure in app

<img src="assets/screenshot_20260320_161059_com.example.oh_claw.jpg" width="300" />

### 3. (Optional) Background survice
1. turn on "后台服务" toggle
2. then, whenever a `message_in.json` is pushed to oh_claw app's path(`/data/app/el2/100/base/com.example.oh_claw/haps/entry/files`, attached img should be pushed to `~/files/assets`), the app would generate AI response and store in `message_out.json` in `~/file`. This works when the app is in phone background.
- message_in.json example:
```json
[
  {
    "id": "msg_123456",
    "content": "图里是什么？",
    "images": [
      {
        "path": "claw.png"
      }
    ],
    "timestamp": 1713120000000
  }
]
```
- message_out.json example:
```json
[
  {
    "id":"msg_123456",
    "content":"这是一个扁平化风格的红色卡通小形象：\n整体是圆润的蛋形躯体，带有渐变红色彩效果，头顶有两根粉色触角，搭配黑底青绿色的简约圆眼睛，两侧带有短粗的圆手臂，下方有两条短支撑腿，造型呆萌可爱。",
    "timestamp":1776842159012
  }
]
```