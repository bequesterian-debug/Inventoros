@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-Gravel.ps1"
if errorlevel 1 (
  echo GRAVEL installation failed. Review the error above.
  pause
  exit /b 1
)
echo.
echo GRAVEL is installed. Use the GRAVEL desktop shortcut to start it.
pause
