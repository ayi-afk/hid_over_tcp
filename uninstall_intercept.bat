@echo off
setlocal
rem Uninstalls the Interception driver (requires administrator rights and a reboot).
set "EXE=%~dp0third_party\interception\install-interception.exe"
if not exist "%EXE%" (
    echo Not found: %EXE%
    pause
    exit /b 1
)

net session >nul 2>&1
if errorlevel 1 (
    echo Administrator rights required - restarting with UAC...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

echo Uninstalling the Interception driver...
"%EXE%" /uninstall
if errorlevel 1 (
    echo.
    echo Uninstall failed (exit code %errorlevel%).
    pause
    exit /b 1
)
echo.
echo Done. RESTART the computer for the driver to be removed completely.
pause
