@echo off
chcp 65001 >nul
cd /d "%~dp0"
title AutoSwitch
if "%~1"=="" (
    :: без аргументов — запуск в ТРЕЕ (скрыто), напрямую через powershell
    powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%~dp0AutoSwitch.ps1" -Tray
) else (
    :: с аргументами (например -InstallAutostart) — видимая консоль, чтобы видеть результат
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AutoSwitch.ps1" %*
)
exit /b