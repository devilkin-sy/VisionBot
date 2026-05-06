# File Sync Service

### Features

HarmonyOS Next file sync service for synchronizing files between two application sandboxes:
- Define source and target package names in `src/main.cpp`:
```cpp
const std::string PACKAGE_A = "com.example.finger";  // Source package A
const std::string PACKAGE_B = "com.example.oh_claw";  // Target package B
```
- Configure sync relationships in `createSyncConfigs()` function in `src/main.cpp`:
```cpp
// Examples: 
// define file level sync: package_a/message_in.json -> package_b/message_in.json
configs.push_back({
    getAppBasePath(PACKAGE_A) + "/message_in.json",
    getAppBasePath(PACKAGE_B) + "/message_in.json",
    SYNC_FILE
});

// define folder level sync: package_a/in -> package_b/in
configs.push_back({
    getAppBasePath(PACKAGE_A) + "/in",
    getAppBasePath(PACKAGE_B) + "/in",
    SYNC_DIRECTORY
});
```
- Default sync relationships (`<filesDir>` like `/data/app/el2/100/base/com.example.oh_claw/haps/entry/files`):
    - `PACKAGE_A`'s `<filesDir>/assets` → `PACKAGE_B` (monitor new/modified files)
    - `PACKAGE_A`'s `<filesDir>/in` → `PACKAGE_B` (monitor new/modified files)
    - `PACKAGE_B`'s `<filesDir>/out` → `PACKAGE_A` (monitor new/modified files)

### Build and Deploy
```bash
build_and_push.bat
```
This script automatically completes: build project → stop any running old service → push executable to device → set execute permissions

### Usage

1. Run in hdc shell (stop by closing hdc shell or `ctrl+c`)
    ```bash
    hdc shell
    cd /data/local/tmp
    ./file_sync_svc
    ```

2. Run in background (nohup)
    ```bash
    # Start
    hdc shell "nohup /data/local/tmp/file_sync_svc > /data/local/tmp/file_sync.log 2>&1 &"
    # Stop service
    # Method 1: Use pkill
    hdc shell "pkill -9 file_sync_svc 2>/dev/null || true"
    # Method 2: Use killall
    hdc shell "killall -9 file_sync_svc 2>/dev/null || true"
    # Method 3: Use pidof
    hdc shell "kill -9 $(pidof file_sync_svc) 2>/dev/null || true"
    ```
