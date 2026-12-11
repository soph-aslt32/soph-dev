@echo off
rem ============================================================
rem  install-notify.cmd - builds the VS Code extension that tells
rem  you when Claude Code waits for you (approval, answer, done,
rem  error) in a dev environment, and installs it into the VS Code
rem  on Windows (notify-extension\Build-Vsix.ps1 -Install).
rem  The extension is optional. It runs only in the windows of the
rem  dev environments made by this tool. See README 6.8.
rem
rem  Double-click this file in Explorer (or run it from
rem  PowerShell / Command Prompt). It takes no arguments.
rem
rem  "-ExecutionPolicy Bypass" below applies only to the
rem  powershell.exe started here, which is the same effect as
rem  "Set-ExecutionPolicy -Scope Process Bypass". The execution
rem  policy of this PC is not changed.
rem
rem  Keep this file ASCII-only with CRLF line endings: cmd.exe
rem  reads batch files in the console code page, not UTF-8.
rem ============================================================
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0notify-extension\Build-Vsix.ps1" -Install
set "RC=%ERRORLEVEL%"
echo.
rem Keep the window open when started by double-click.
pause
exit /b %RC%
