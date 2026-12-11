@echo off
chcp 65001 >nul
cd /d "%~dp0"
title AutoSwitch
if exist "%~dp0AutoSwitch.exe" (
    "%~dp0AutoSwitch.exe" %*
) else (
    if "%~1"=="" (
        powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0AutoSwitch.ps1" -Tray
    ) else (
        powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AutoSwitch.ps1" %*
    )
)
exit /b
