@echo off
setlocal EnableExtensions

set "APP=%~dp0App.ahk"
set "AHK_URL=https://www.autohotkey.com/download/ahk-v2.exe"
set "AHK_INSTALLER=%TEMP%\ahk-v2-setup.exe"

if not exist "%APP%" (
    echo Could not find App.ahk next to Start.bat.
    pause
    exit /b 1
)

call :FindAhk
if defined AHK goto :Launch

echo AutoHotkey v2 is required to run SFC ScriptHub, but it was not found on this PC.
echo.
choice /c YN /m "Do you want this script to download and install AutoHotkey v2 now?"
if errorlevel 2 (
    echo.
    echo Cancelled. You can install AutoHotkey v2 manually from:
    echo https://www.autohotkey.com/
    pause
    exit /b 1
)

echo.
echo Downloading AutoHotkey v2 from autohotkey.com...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ErrorActionPreference='Stop'; [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; Invoke-WebRequest -Uri $env:AHK_URL -OutFile $env:AHK_INSTALLER -UseBasicParsing"
if errorlevel 1 (
    del /q "%AHK_INSTALLER%" >nul 2>&1
    echo.
    echo Failed to download AutoHotkey v2. Check your internet connection or install it manually from:
    echo https://www.autohotkey.com/
    pause
    exit /b 1
)

if not exist "%AHK_INSTALLER%" (
    echo.
    echo Download did not complete. Please install AutoHotkey v2 manually from:
    echo https://www.autohotkey.com/
    pause
    exit /b 1
)

echo Installing AutoHotkey v2...
start "" /wait "%AHK_INSTALLER%" /silent
set "INST_ERR=%ERRORLEVEL%"
del /q "%AHK_INSTALLER%" >nul 2>&1

if not "%INST_ERR%"=="0" (
    echo.
    echo AutoHotkey v2 installer failed (exit code %INST_ERR%).
    echo You can try installing manually from https://www.autohotkey.com/
    pause
    exit /b %INST_ERR%
)

call :FindAhk
if not defined AHK (
    echo.
    echo AutoHotkey v2 finished installing, but its executable was not found.
    echo Try double-clicking App.ahk directly.
    pause
    exit /b 1
)

:Launch
echo Launching SFC ScriptHub...
start "" "%AHK%" "%APP%"
exit /b 0

:FindAhk
set "AHK="
set "IS64=0"
if /i "%PROCESSOR_ARCHITECTURE%"=="AMD64" set "IS64=1"
if /i "%PROCESSOR_ARCHITECTURE%"=="ARM64" set "IS64=1"
if /i "%PROCESSOR_ARCHITEW6432%"=="AMD64" set "IS64=1"
if /i "%PROCESSOR_ARCHITEW6432%"=="ARM64" set "IS64=1"

if defined ProgramW6432 call :TryDir "%ProgramW6432%\AutoHotkey\v2"
if not defined AHK call :TryDir "%ProgramFiles%\AutoHotkey\v2"
if not defined AHK call :TryDir "%LOCALAPPDATA%\Programs\AutoHotkey\v2"
if not defined AHK call :TryReg "HKCU\SOFTWARE\AutoHotkey"
if not defined AHK call :TryReg "HKLM\SOFTWARE\AutoHotkey"
exit /b 0

:TryReg
for /f "tokens=2,*" %%A in ('reg query "%~1" /v InstallDir 2^>nul ^| findstr /i "InstallDir"') do (
    if not defined AHK call :TryDir "%%B\v2"
)
exit /b 0

:TryDir
if defined AHK exit /b 0
if "%IS64%"=="1" (
    if exist "%~1\AutoHotkey64.exe" set "AHK=%~1\AutoHotkey64.exe"
)
if not defined AHK (
    if exist "%~1\AutoHotkey32.exe" set "AHK=%~1\AutoHotkey32.exe"
)
exit /b 0
