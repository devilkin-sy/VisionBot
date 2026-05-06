# File Sync Service

### 功能

HarmonyOS Next 文件同步服务，用于在两个应用沙箱之间同步文件：
- 在`src/main.cpp`定义包名：
```cpp
const std::string PACKAGE_A = "com.example.finger";  // 源包A
const std::string PACKAGE_B = "com.example.oh_claw";  // 目标包B
```
- 在`src/main.cpp`的`createSyncConfigs()`函数中配置同步关系：
```cpp
// 示例: 
// 文件级同步关系: package_a/message_in.json -> package_b/message_in.json
configs.push_back({
    getAppBasePath(PACKAGE_A) + "/message_in.json",
    getAppBasePath(PACKAGE_B) + "/message_in.json",
    SYNC_FILE
});

// 文件夹级同步关系: package_a/in -> package_b/in
configs.push_back({
    getAppBasePath(PACKAGE_A) + "/in",
    getAppBasePath(PACKAGE_B) + "/in",
    SYNC_DIRECTORY
});
```
- 默认同步关系(`<filesDir>`如`/data/app/el2/100/base/com.example.oh_claw/haps/entry/files`)：
    - `PACKAGE_A`的`<filesDir>/assets` → `PACKAGE_B`（监控新增/修改的文件）
    - `PACKAGE_A`的`<filesDir>/in` → `PACKAGE_B`（监控新增/修改的文件）
    - `PACKAGE_B`的`<filesDir>/out` → `PACKAGE_A`（监控新增/修改的文件）

### 编译与部署
```bash
build_and_push.bat
```
该脚本会自动完成：编译项目->停止可能正在运行的旧服务->将可执行文件推送到设备->设置执行权限

### 使用

1. hdc shell运行(关闭hdc shell或`ctrl+c`停止)
    ```bash
    hdc shell
    cd /data/local/tmp
    ./file_sync_svc
    ```

2. 后台运行（nohup）
```bash
# 启动
hdc shell "nohup /data/local/tmp/file_sync_svc > /data/local/tmp/file_sync.log 2>&1 &"
# 停止服务
# 方法1：使用 pkill
hdc shell "pkill -9 file_sync_svc 2>/dev/null || true"
# 方法2：使用 killall
hdc shell "killall -9 file_sync_svc 2>/dev/null || true"
# 方法3：使用 pidof
hdc shell "kill -9 $(pidof file_sync_svc) 2>/dev/null || true"
```
