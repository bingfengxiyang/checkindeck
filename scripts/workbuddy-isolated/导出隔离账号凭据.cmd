@echo off
setlocal
set "ACCOUNT=%~1"
if "%ACCOUNT%"=="" set /p "ACCOUNT=Logged-in WorkBuddy phone number: "
if "%ACCOUNT%"=="" exit /b 1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0export_isolated_credential.ps1" -Account "%ACCOUNT%"
echo.
pause
