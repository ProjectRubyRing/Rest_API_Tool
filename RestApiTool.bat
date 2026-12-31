@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File "%~dp0RestApiTool.ps1"
set "result=%errorlevel%"
if not "%result%"=="0" (
    echo REST API Client failed to start. Please check the error above.
    pause
)
exit /b %result%
