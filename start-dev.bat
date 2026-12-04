@echo off
rem RAKUB HR Payroll - starts the development backend and frontend.
rem Double-click this file. Two windows open:
rem   "RHRM Backend"  - API on http://127.0.0.1:8000 (restarts itself when backend code changes)
rem   "RHRM Frontend" - website on http://localhost:3000
rem To stop the software, close those two windows.

cd /d "%~dp0"

start "RHRM Backend" powershell -NoExit -ExecutionPolicy Bypass -File "%~dp0backend\tools\dev.ps1" -Reload
start "RHRM Frontend" /d "%~dp0frontend" cmd /k npm run dev

echo Starting RAKUB HR Payroll...
echo The website opens in your browser in about 20 seconds.
timeout /t 20 /nobreak >nul
start "" http://localhost:3000
