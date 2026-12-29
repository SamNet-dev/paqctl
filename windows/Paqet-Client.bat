@echo off
:: Paqet Client Manager Launcher
:: Double-click to run

:: Check for admin rights
set "SELF=%~f0"
fltmc >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting Administrator privileges...
    powershell -NoProfile -Command "$q=[char]34; Start-Process cmd.exe -Verb RunAs -ArgumentList ('/c '+$q+$q+$env:SELF+$q+$q)"
    exit /b
)

echo.
echo ===============================================
echo   PAQET CLIENT MANAGER (v1.1.1)
echo ===============================================
echo.
echo   Launching Paqet Client Interactive Menu...
echo   From the menu, you can connect, tune KCP profiles,
echo   enable Windows Turbo Mode, or set up Auto-Reconnect.
echo.
echo   Once connected, configure your browser:
echo   SOCKS Host: 127.0.0.1    Port: 1080 (or custom SOCKS port)
echo   Select SOCKS v5 and check "Proxy DNS when using SOCKS v5"
echo.
echo ===============================================
echo.

:: Run the PowerShell script with paqet backend
powershell -ExecutionPolicy Bypass -NoExit -File "%~dp0paqet-client.ps1" -Backend paqet
