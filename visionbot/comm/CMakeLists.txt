cmake_minimum_required(VERSION 3.16)

# Cross-compilation settings must be set before project()
if(NOT DEFINED ENV{OHOS_NDK})
    message(FATAL_ERROR "OHOS_NDK environment variable is not set")
endif()

set(OHOS_NDK "$ENV{OHOS_NDK}")
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_SYSROOT "${OHOS_NDK}/sysroot")

if(CMAKE_HOST_WIN32)
    set(CLANG_SUFFIX ".exe")
else()
    set(CLANG_SUFFIX "")
endif()

set(CMAKE_C_COMPILER "${OHOS_NDK}/llvm/bin/clang${CLANG_SUFFIX}")
set(CMAKE_CXX_COMPILER "${OHOS_NDK}/llvm/bin/clang++${CLANG_SUFFIX}")
set(CMAKE_C_COMPILER_TARGET aarch64-linux-ohos)
set(CMAKE_CXX_COMPILER_TARGET aarch64-linux-ohos)

set(CMAKE_FIND_ROOT_PATH "${OHOS_NDK}/sysroot")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)

project(FileSyncService)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(CMAKE_CXX_FLAGS "${CMAKE_CXX_FLAGS} -fPIC -D__MUSL__")

include_directories(
    ${OHOS_NDK}/sysroot/usr/include
    include
)

link_directories(
    ${OHOS_NDK}/sysroot/usr/lib/aarch64-linux-ohos
    ${OHOS_NDK}/llvm/lib/aarch64-linux-ohos
)

# Main service executable
add_executable(file_sync_service
    src/main.cpp
)

target_link_libraries(file_sync_service
    c++
    m
    z
    ace_ndk.z.so
    hilog_ndk.z.so
)

set_target_properties(file_sync_service PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin"
)
