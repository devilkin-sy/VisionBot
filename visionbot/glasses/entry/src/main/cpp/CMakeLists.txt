# 最低CMake版本要求
cmake_minimum_required(VERSION 3.10)

# 项目名称
project(handtracking)

# 设置C++标准
set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(ONNX_INCLUDE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/onnxruntime/include)
set(OPENCV_INCLUDE_DIR ${CMAKE_CURRENT_SOURCE_DIR}/third_party/opencv/include/opencv4)
include_directories(${CMAKE_CURRENT_SOURCE_DIR} ${ONNX_INCLUDE_DIR} ${OPENCV_INCLUDE_DIR})

# 设置HarmonyOS开发环境变量
set(OPENHARMONY_ROOT_DIR $ENV{OHOS_SDK_HOME}/native)
set(SYSCAP_INCLUDE_DIR ${OPENHARMONY_ROOT_DIR}/syscap)
# 第三方库路径（使用预编译的库文件）
set(LIBRARY_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/../../../libs/arm64-v8a)

# 包含目录
include_directories(
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${SYSCAP_INCLUDE_DIR}
    ${CMAKE_SOURCE_DIR}/../../../commonlibrary/c_utils/napi
    ${CMAKE_SOURCE_DIR}/../../../ndk/native/ohos/napi
)

# 添加N-API接口文件
add_library(handtracking SHARED
    HandTracking.cpp
    handtracking_napi.cpp HandTracking.cpp HandTracking.h)
#target_link_libraries(handtracking PUBLIC libace_napi.z.so)

#find_library(NAPI_LIB napi)
#find_library(OHOSNATIVE_LIB ohosnative)
#find_library(LOG_LIB hilog_ndk.z)
find_library(ACE_NAPI_LIB ace_napi.z)
target_link_libraries(handtracking PUBLIC ${ACE_NAPI_LIB})
target_link_libraries(handtracking PUBLIC libhilog_ndk.z.so)

# 链接库目录
target_link_directories(handtracking PRIVATE
    ${LIBRARY_ROOT}
)
# 链接系统库
target_link_libraries(handtracking PRIVATE
    # N-API库
#    napi
#    ohosnative
    # 第三方库
    libonnxruntime.so
    libopencv_core.so
    libopencv_imgproc.so
    libopencv_imgcodecs.so
    libopencv_highgui.so
    # 系统库
#    c++
#    m
#    dl
#    z
#    log
)
# 设置编译选项
target_compile_options(handtracking PRIVATE
    -O2
    -Wall
    -fPIC
    -fexceptions
    -std=c++14
    -D__MUSL__
)
# 设置输出目录
set_target_properties(handtracking PROPERTIES
    LIBRARY_OUTPUT_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR}/../../../build/default/intermediates/cxx/Debug/default/obj/arm64-v8a
)