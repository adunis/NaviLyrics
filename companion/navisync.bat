@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0navisync.ps1" %*
pause
