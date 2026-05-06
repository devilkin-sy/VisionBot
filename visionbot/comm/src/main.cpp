#include <iostream>
#include <fstream>
#include <string>
#include <vector>
#include <thread>
#include <chrono>
#include <atomic>
#include <cstdlib>
#include <csignal>
#include <nlohmann/json.hpp>
#include <sys/stat.h>
#include <dirent.h>
#include <cstring>
#include <sys/time.h>
#include <unordered_map>
#include <algorithm>

using json = nlohmann::json;

// 同步的两个应用包名常量
const std::string PACKAGE_A = "com.example.finger";  // 源包A
const std::string PACKAGE_B = "com.example.oh_claw";  // 目标包B

// 应用包名列表
const std::vector<std::string> PACKAGES = {PACKAGE_A, PACKAGE_B};

enum SyncType {
    SYNC_FILE,
    SYNC_DIRECTORY
};

struct SyncConfig {
    std::string source_path;
    std::string dest_path;
    SyncType type;
};

std::string getAppBasePath(const std::string& packageName) {
    return "/data/app/el2/100/base/" + packageName + "/haps/entry/files";
}

std::vector<SyncConfig> createSyncConfigs() {
    std::vector<SyncConfig> configs;
    
    // configs.push_back({
    //     getAppBasePath(PACKAGE_A) + "/message_in.json",
    //     getAppBasePath(PACKAGE_B) + "/message_in.json",
    //     SYNC_FILE
    // });
    
    // configs.push_back({
    //     getAppBasePath(PACKAGE_B) + "/message_out.json",
    //     getAppBasePath(PACKAGE_A) + "/message_out.json",
    //     SYNC_FILE
    // });
    
    configs.push_back({
        getAppBasePath(PACKAGE_A) + "/assets",
        getAppBasePath(PACKAGE_B) + "/assets",
        SYNC_DIRECTORY
    });
    
    configs.push_back({
        getAppBasePath(PACKAGE_A) + "/in",
        getAppBasePath(PACKAGE_B) + "/in",
        SYNC_DIRECTORY
    });
    
    configs.push_back({
        getAppBasePath(PACKAGE_B) + "/out",
        getAppBasePath(PACKAGE_A) + "/out",
        SYNC_DIRECTORY
    });
    
    return configs;
}

std::atomic<bool> g_running(true);

// 检查文件是否存在
bool fileExists(const std::string& path) {
    struct stat buffer;
    return (stat(path.c_str(), &buffer) == 0);
}

// 检查目录是否存在
bool dirExists(const std::string& path) {
    struct stat buffer;
    return (stat(path.c_str(), &buffer) == 0 && S_ISDIR(buffer.st_mode));
}

// 获取文件修改时间
time_t getFileMTime(const std::string& path) {
    struct stat buffer;
    if (stat(path.c_str(), &buffer) != 0) {
        return 0;
    }
    return buffer.st_mtime;
}

// 复制文件
bool copyFile(const std::string& src, const std::string& dst) {
    std::ifstream srcFile(src, std::ios::binary);
    if (!srcFile.is_open()) {
        return false;
    }
    
    std::ofstream dstFile(dst, std::ios::binary);
    if (!dstFile.is_open()) {
        srcFile.close();
        return false;
    }
    
    dstFile << srcFile.rdbuf();
    
    srcFile.close();
    dstFile.close();
    
    return true;
}

// 列出目录中的所有文件
std::vector<std::string> listFiles(const std::string& dirPath) {
    std::vector<std::string> files;
    DIR* dir = opendir(dirPath.c_str());
    if (!dir) {
        return files;
    }
    
    struct dirent* entry;
    while ((entry = readdir(dir)) != nullptr) {
        if (entry->d_type == DT_REG) {
            files.push_back(entry->d_name);
        }
    }
    
    closedir(dir);
    return files;
}

struct DirectorySyncState {
    std::unordered_map<std::string, time_t> file_mtimes;
};

struct SyncState {
    std::unordered_map<std::string, time_t> file_mtimes;
    std::unordered_map<std::string, DirectorySyncState> dir_states;
};

SyncState initializeSyncState(const std::vector<SyncConfig>& configs) {
    SyncState state;
    
    for (const auto& config : configs) {
        if (config.type == SYNC_FILE) {
            state.file_mtimes[config.source_path] = getFileMTime(config.source_path);
        } else if (config.type == SYNC_DIRECTORY) {
            if (dirExists(config.source_path)) {
                auto files = listFiles(config.source_path);
                DirectorySyncState dir_state;
                for (const auto& file : files) {
                    std::string file_path = config.source_path + "/" + file;
                    dir_state.file_mtimes[file] = getFileMTime(file_path);
                }
                state.dir_states[config.source_path] = dir_state;
            }
        }
    }
    
    return state;
}

// 同步文件
bool syncFiles(const std::string& srcPath, const std::string& dstPath) {
    if (!fileExists(srcPath)) {
        std::cerr << "源文件不存在: " << srcPath << std::endl;
        return false;
    }
    
    if (copyFile(srcPath, dstPath)) {
        std::cout << "成功同步文件: " << srcPath << " -> " << dstPath << std::endl;
        return true;
    } else {
        std::cerr << "同步文件失败: " << srcPath << " -> " << dstPath << std::endl;
        return false;
    }
}

// 同步目录
bool syncDirectory(const std::string& srcDir, const std::string& dstDir) {
    // 确保目标目录存在
    if (!dirExists(dstDir)) {
        std::string mkdir_cmd = "mkdir -p " + dstDir;
        if (system(mkdir_cmd.c_str()) != 0) {
            std::cerr << "创建目标目录失败: " << dstDir << std::endl;
            return false;
        }
    }
    
    // 列出源目录中的所有文件
    auto src_files = listFiles(srcDir);
    
    for (const auto& file : src_files) {
        std::string src_path = srcDir + "/" + file;
        std::string dst_path = dstDir + "/" + file;
        
        if (syncFiles(src_path, dst_path)) {
            std::cout << "成功同步目录文件: " << src_path << " -> " << dst_path << std::endl;
        }
    }
    
    return true;
}

// 检查并同步文件变化
void checkAndSyncFiles(SyncState& state, const std::vector<SyncConfig>& configs) {
    for (const auto& config : configs) {
        if (config.type == SYNC_FILE) {
            time_t current_mtime = getFileMTime(config.source_path);
            if (current_mtime > state.file_mtimes[config.source_path]) {
                syncFiles(config.source_path, config.dest_path);
                state.file_mtimes[config.source_path] = current_mtime;
            }
        } else if (config.type == SYNC_DIRECTORY) {
            if (dirExists(config.source_path)) {
                auto current_files = listFiles(config.source_path);
                auto& dir_state = state.dir_states[config.source_path];
                
                for (const auto& file : current_files) {
                    std::string src_path = config.source_path + "/" + file;
                    std::string dst_path = config.dest_path + "/" + file;
                    time_t current_mtime = getFileMTime(src_path);
                    
                    auto it = dir_state.file_mtimes.find(file);
                    if (it == dir_state.file_mtimes.end() || current_mtime > it->second) {
                        syncFiles(src_path, dst_path);
                        dir_state.file_mtimes[file] = current_mtime;
                    }
                }
            }
        }
    }
}

// 信号处理函数
void signalHandler(int signal) {
    std::cout << "\n接收到信号 " << signal << "，正在关闭服务..." << std::endl;
    g_running = false;
}

int main() {
    std::cout << "========================================" << std::endl;
    std::cout << "File Sync Service for HarmonyOS Next" << std::endl;
    std::cout << "Version: 1.0.0" << std::endl;
    std::cout << "========================================" << std::endl;

    // 设置信号处理
    signal(SIGINT, signalHandler);
    signal(SIGTERM, signalHandler);

    std::cout << "服务启动，开始轮询检查文件变化..." << std::endl;
    std::cout << "监控的应用包名: " << std::endl;
    for (const auto& package : PACKAGES) {
        std::cout << "  - " << package << std::endl;
        std::cout << "    基础路径: " << getAppBasePath(package) << std::endl;
    }
    
    auto syncConfigs = createSyncConfigs();
    std::cout << "同步配置: " << std::endl;
    for (const auto& config : syncConfigs) {
        std::cout << "  - " << (config.type == SYNC_FILE ? "文件" : "目录") << ": " << config.source_path << " -> " << config.dest_path << std::endl;
    }
    std::cout << "按 Ctrl+C 停止服务。" << std::endl;
    std::cout << "========================================" << std::endl;

    // 初始化同步状态
    SyncState syncState = initializeSyncState(syncConfigs);

    // 主循环
    while (g_running.load()) {
        try {
            // 检查并同步文件变化
            checkAndSyncFiles(syncState, syncConfigs);

            // 休眠50毫秒
            std::this_thread::sleep_for(std::chrono::milliseconds(50));

        } catch (const std::exception& e) {
            std::cerr << "主循环错误: " << e.what() << std::endl;
            // 继续运行
        }
    }

    // 优雅关闭
    std::cout << "\n========================================" << std::endl;
    std::cout << "服务已关闭" << std::endl;
    std::cout << "========================================" << std::endl;

    return 0;
}
