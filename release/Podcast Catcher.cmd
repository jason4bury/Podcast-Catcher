@echo off
rem Podcast Catcher - double-click to start it.
rem Each time, this makes (or refreshes) the Podcast Catcher shortcut in this folder and in the Start menu,
rem then starts Podcast Catcher from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Podcast Catcher without a console window.
rem The execution-policy bypass applies to Podcast Catcher's own run only; no Windows settings are changed.
rem If Podcast Catcher doesn't open, run   "Podcast Catcher.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Podcast-Catcher.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-PodcastCatcherShortcut.ps1" -Launch
if errorlevel 1 pause
