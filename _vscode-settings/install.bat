@echo off
rem ==========================================================================
rem  VS Code setup launcher
rem  Double-click this file. It runs, in the same folder:
rem    1. install_fonts.ps1 (install fonts in fonts\*.zip for the current user)
rem    2. install.ps1       (always runs, even if step 1 fails)
rem  (-ExecutionPolicy Bypass also allows running downloaded scripts)
rem
rem  Keep this file ASCII only (no Japanese), and CRLF line endings.
rem ==========================================================================
title VS Code Setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install_fonts.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
set "RC=%ERRORLEVEL%"
echo.
pause
exit /b %RC%
