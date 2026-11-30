@echo off
setlocal
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Instalar-XCross-Mobile.ps1" %*
set "xcross_install_result=%ERRORLEVEL%"
echo.
pause
exit /b %xcross_install_result%
