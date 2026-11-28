@echo off
setlocal
chcp 65001 >nul
pushd "%~dp0"
echo Starting runtime installer. Please keep this window open.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0install_runtime.ps1" %*
set "INSTALL_RESULT=%ERRORLEVEL%"
echo.
if not "%INSTALL_RESULT%"=="0" echo Installation failed. See .install-logs for details.
if "%INSTALL_RESULT%"=="0" echo Runtime installer completed successfully.
popd
if /I not "%~1"=="-CheckOnly" pause
exit /b %INSTALL_RESULT%
