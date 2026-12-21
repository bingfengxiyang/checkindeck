@echo off
setlocal
set "ACCOUNT=%~1"
if "%ACCOUNT%"=="" set /p "ACCOUNT=WorkBuddy phone number: "
if "%ACCOUNT%"=="" exit /b 1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0launch_isolated.ps1" -Account "%ACCOUNT%"
echo.
pause
