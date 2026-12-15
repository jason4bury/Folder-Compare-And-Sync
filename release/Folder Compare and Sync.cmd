@echo off
rem Folder Compare and Sync - double-click to start it.
rem Each time, this makes (or refreshes) the Folder Compare and Sync shortcut in this folder and in the Start menu,
rem then starts Folder Compare and Sync from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Folder Compare and Sync without a console window.
rem The execution-policy bypass applies to Folder Compare and Sync's own run only; no Windows settings are changed.
rem If Folder Compare and Sync doesn't open, run   "Folder Compare and Sync.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Folder-Compare-And-Sync.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-FolderCompareAndSyncShortcut.ps1" -Launch
if errorlevel 1 pause
