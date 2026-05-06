#include "HandTracking.h"
#include <napi/native_api.h>
#include <vector>
#include <memory>
#include "hilog/log.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200  // 全局domain宏，标识业务领域
#define LOG_TAG "mytest"   // 全局tag宏，标识模块日志tag

static std::unique_ptr<PalmDetector> g_palmDetector = nullptr;
static std::unique_ptr<HandLandmarkDetector> g_handDetector = nullptr;

// 初始化函数
static napi_value Init(napi_env env, napi_callback_info info)
{
    size_t argc = 3;
    napi_value argv[3];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    
    // 获取参数
    char anchorsPath[256];
    char palmModelPath[256];
    char handModelPath[256];
    
    size_t result;
    napi_get_value_string_utf8(env, argv[0], anchorsPath, sizeof(anchorsPath), &result);
    napi_get_value_string_utf8(env, argv[1], palmModelPath, sizeof(palmModelPath), &result);
    napi_get_value_string_utf8(env, argv[2], handModelPath, sizeof(handModelPath), &result);
    
    // 加载锚点
    std::vector<Anchor> anchors = HandTrackingUtils::loadAnchors(anchorsPath);
    if(!anchors.empty()) {
        OH_LOG_INFO(LOG_APP, "加载锚点文件成功");
    }
    else{
        OH_LOG_ERROR(LOG_APP, "锚点文件加载为空");
        napi_value errorCode; 
        napi_create_int32(env, -1, &errorCode);  // 返回错误码 -4
        return errorCode;
    }


    // 创建检测器
    g_palmDetector = std::make_unique<PalmDetector>(palmModelPath, anchors);
    if (!g_palmDetector) {
        OH_LOG_ERROR(LOG_APP, "手掌检测模型初始化失败");
        napi_value errorCode;
        napi_create_int32(env, -2, &errorCode);  // 返回错误码 -5
        return errorCode;
    }
    OH_LOG_INFO(LOG_APP, "手掌检测模型初始化成功");
    g_handDetector = std::make_unique<HandLandmarkDetector>(handModelPath);
    if (!g_handDetector) {
        OH_LOG_ERROR(LOG_APP, "指尖检测模型初始化失败");
        napi_value errorCode;
        napi_create_int32(env, -3, &errorCode);  // 返回错误码 -5
        return errorCode;
    }
    OH_LOG_INFO(LOG_APP, "指尖检测模型初始化成功");
    
    napi_value resultValue;
    napi_create_int32(env, 0, &resultValue);
    return resultValue;
}

// 处理图像
static napi_value ProcessImage(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value argv[4];
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    
    // 获取图像参数
    napi_typedarray_type arrayType;
    size_t length;
    void* data;
    napi_value arrayBuffer;
    size_t byteOffset;
    
    napi_get_typedarray_info(env, argv[0], &arrayType, &length, &data, &arrayBuffer, &byteOffset);
    
    int32_t width, height, channels;
    napi_get_value_int32(env, argv[1], &width);
    napi_get_value_int32(env, argv[2], &height);
    napi_get_value_int32(env, argv[3], &channels);
    
    // 创建OpenCV Mat
    cv::Mat inputImage(height, width, CV_8UC(channels), data);
    // OH_LOG_INFO(LOG_APP, "输入图像的长宽维度分别为: %{public}d, %{public}d, %{public}d", inputImage.rows, inputImage.cols, inputImage.dims);
    cv::Mat resultImage = inputImage.clone();
    
    // 掌部检测
    PalmDetection palm_result = g_palmDetector->detect(inputImage);
    
    if (palm_result.valid) {
        // 手部关键点检测
        OH_LOG_INFO(LOG_APP, "手掌检测成功");
        HandLandmark hand_result = g_handDetector->infer(inputImage, palm_result.bbox, palm_result.keypoints);
        
        if (hand_result.valid) {
            // 绘制关键点
            OH_LOG_INFO(LOG_APP, "指尖检测成功");
            // 画图/截图
//            HandTrackingUtils::drawHandLandmarks(resultImage, hand_result);
            resultImage = HandTrackingUtils::cropFingertipRegion(resultImage, hand_result);
        }
    }
    
    // 返回结果图像数据
    size_t byteLength = resultImage.total() * resultImage.elemSize();
    napi_value outputArrayBuffer;
    void* outputData;
    napi_create_arraybuffer(env, byteLength, &outputData, &outputArrayBuffer);
    
    // 复制数据
    memcpy(outputData, resultImage.data, byteLength);
    
    napi_value outputArray;
    napi_create_typedarray(env, napi_uint8_array, byteLength, outputArrayBuffer, 0, &outputArray);
    
    return outputArray;
}

// 模块导出
static napi_value ModuleInit(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        { "Init", nullptr, Init, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "ProcessImage", nullptr, ProcessImage, nullptr, nullptr, nullptr, napi_default, nullptr }
    };
    
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}

// 模块注册
static napi_module handtracking_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = ModuleInit,
    .nm_modname = "handtracking",
    .nm_priv = nullptr,
    .reserved = {0}
};

extern "C" __attribute__((constructor)) void RegisterModule()
{
    napi_module_register(&handtracking_module);
}