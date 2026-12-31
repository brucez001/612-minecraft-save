@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0sync.ps1" download
set "rc=%ERRORLEVEL%"
if not "%rc%"=="0" pause
exit /b %rc%
