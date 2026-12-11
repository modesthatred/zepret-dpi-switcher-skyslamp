@echo off
chcp 65001 >nul
cd /d "%~dp0"
title AutoSwitch (console)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AutoSwitch.ps1" %*
pause