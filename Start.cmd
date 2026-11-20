@echo off
cd /d "%~dp0"
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File "%~dp0AutoLens.ps1" -Mode Gui
if errorlevel 1 pause
