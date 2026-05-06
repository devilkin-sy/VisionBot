@echo off
set NINJA_PATH="D:/Program Files/Huawei/DevEco Studio/sdk/default/openharmony/native/build-tools/cmake/bin/ninja.exe"
set BUILD_DIR=build
set REMOTE_DIR=/data/local/tmp

set EXECUTABLE_NAME=file_sync_service
set REMOTE_EXECUTABLE_NAME=file_sync_svc

echo ========================================
echo [1/4] Building project...
echo ========================================
rmdir /s /q %BUILD_DIR%
if not exist %BUILD_DIR% mkdir %BUILD_DIR%
cd %BUILD_DIR%

if not exist build.ninja (
    echo [INFO] build.ninja not found. Running CMake...
    "D:/Program Files/Huawei/DevEco Studio/sdk/default/openharmony/native/build-tools/cmake/bin/cmake.exe" -G Ninja -DCMAKE_MAKE_PROGRAM=%NINJA_PATH% ..
    if %errorlevel% neq 0 (
        echo CMake configuration failed!
        cd ..
	pause
        exit /b %errorlevel%
    )
)
%NINJA_PATH%
if %errorlevel% neq 0 (
    echo Build failed!
    cd ..
	pause
    exit /b %errorlevel%
)

pushd bin
hdc shell rm -rf %REMOTE_DIR%/%REMOTE_EXECUTABLE_NAME%
hdc file send %EXECUTABLE_NAME% %REMOTE_DIR%/%REMOTE_EXECUTABLE_NAME%
hdc shell chmod u+x %REMOTE_DIR%/%REMOTE_EXECUTABLE_NAME%
if %errorlevel% neq 0 (
    echo [ERROR] Failed to push %REMOTE_EXECUTABLE_NAME%!
    popd
    exit /b %errorlevel%
)

echo ========================================
echo [SUCCESS] Build and push completed!
echo ========================================
echo Remote executable: %REMOTE_DIR%/%REMOTE_EXECUTABLE_NAME%
echo Run with: hdc shell %REMOTE_DIR%/%REMOTE_EXECUTABLE_NAME%

pause
