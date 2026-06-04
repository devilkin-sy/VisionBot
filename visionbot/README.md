
# VisionBot Core

Core implementation of VisionBot: the first visual entry for HarmonyOS smart glasses.

<p align="center">
    <img alt="visionbot-architecture" src="../assets/VisionBot.svg" width="800">
</p>

## Architecture Overview

VisionBot consists of three main components:

```
visionbot/
├── glasses   # Glasses-end runtime (frontend perception)
├── phone     # Phone-end runtime (backend agent)
└── comm      # Glass-phone communication
```

### 1. glasses
Glasses-end runtime responsible for environmental perception:
- **Audio**: Microphone input, speech recognition (ASR), text-to-speech (TTS)
- **Vision**: Camera capture, real-time preview
- **Interaction**: Voice commands, task initiation
- **Supported Tasks**: retrieve (find object), aicoach (fitness coach), poker (card game assistant)

### 2. phone
Phone-end runtime as backend AI agent:
- **AI Integration**: OpenAI-compatible API (Doubao, etc.)
- **Task Processing**: Multi-task support with memory
- **Modes**: 
  - Foreground: Chat interface
  - Background: Service mode for VisionBot
- **Task Queue**: Sequential task processing

### 3. comm
File sync service for communication between glasses and phone:
- Sync files between two application sandboxes
- Default sync relationships:
  - `glasses/assets` → `phone/assets` (image files)
  - `glasses/in` → `phone/in` (incoming messages)
  - `phone/out` → `glasses/out` (outgoing responses)

## Quick Start

### 1. Build Signing Configuration
Create signing configs in `build-profile.json5` for both `glasses` and `phone` projects.

### 2. Deploy Communication Service
```bash
cd comm
build_and_push.bat  # Windows
# or
./build_and_push.sh  # Mac

hdc shell "nohup /data/local/tmp/file_sync_svc > /data/local/tmp/file_sync.log 2>&1 &"
```

### 3. Run Applications
1. Open `glasses` folder in DevEco Studio and run
2. Open `phone` folder in DevEco Studio and run
3. Configure API key in phone app settings

### 4. Use Retrieve Mode
1. Click "Start Listening" in glasses app
2. Speak like "Find my watch"
3. Move around - VisionBot will continuously analyze camera frames
4. When target found, you'll get voice notification

## Message Format

### Input (glasses → phone)
```json
[
  {
    "id": "task_retrieve_123456",
    "task": "retrieve",
    "content": "找到水杯",
    "images": [
      {
        "path": "image_001.jpg"
      }
    ],
    "timestamp": 1713120000000
  }
]
```

### Output (phone → glasses)
```json
[
  {
    "id": "task_retrieve_123456",
    "content": "水杯在你的左前方，距离约2米",
    "timestamp": 1713120005000
  }
]
```

## Supported Tasks

| Task | Description |
|------|-------------|
| `retrieve` | Find specific objects through continuous visual analysis |
| `aicoach` | Fitness coach with motion feedback and counting |
| `poker` | Card game assistant analyzing game state |

