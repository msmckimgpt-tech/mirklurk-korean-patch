@echo off
setlocal
if not exist "%~dp0installer\patcher.ps1" (
  echo Extract the whole ZIP archive first, then run this file again.
  pause
  exit /b 1
)
set "PSModulePath="
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0installer\patcher.ps1" -Mode restore %*
set "KOPATCH_RC=%ERRORLEVEL%"
echo.
if not defined KOPATCH_NOPAUSE pause
exit /b %KOPATCH_RC%
