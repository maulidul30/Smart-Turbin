@echo off
REM Build & install Flutter Windows app ke C:\Program Files\smart_turbin_app
REM Pakai script ini setiap kali ada perubahan kode

cd /d "C:\smart-turbin\1\smart_turbin_app\smart_turbin_app"

echo [1/5] Cleaning old build artifacts...
rmdir /s /q "build\windows" 2>nul

echo [2/5] Generating build files (pre-patch)...
call flutter build windows --debug --config-only 2>nul

echo [3/5] Patching Firebase CMake version (3.1 -^> 3.5)...
powershell -Command "(Get-Content 'build\windows\x64\extracted\firebase_cpp_sdk_windows\CMakeLists.txt') -replace 'cmake_minimum_required\(VERSION 3.1\)', 'cmake_minimum_required(VERSION 3.5)' | Set-Content 'build\windows\x64\extracted\firebase_cpp_sdk_windows\CMakeLists.txt'"

if errorlevel 1 (
    echo PATCH FAILED!
    exit /b 1
)

echo [4/5] Building Windows app (4-5 minutes)...
call flutter build windows --debug

if errorlevel 1 (
    echo BUILD FAILED!
    exit /b 1
)

echo [5/5] Running install step...
cd "build\windows\x64"
"C:\Program Files\Microsoft Visual Studio\18\Community\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe" -DBUILD_TYPE=Debug -DCMAKE_INSTALL_PREFIX="C:\Program Files\smart_turbin_app" -P cmake_install.cmake
cd ..\..\..

if errorlevel 1 (
    echo INSTALL FAILED!
    exit /b 1
)

echo.
echo ========================================
echo   BUILD and INSTALL SUCCESS!
echo   App: C:\Program Files\smart_turbin_app\smart_turbin_app.exe
echo ========================================
echo.

REM Auto launch
start "" "C:\Program Files\smart_turbin_app\smart_turbin_app.exe"
