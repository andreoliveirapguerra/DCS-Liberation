@echo off
cd /d "%~dp0"
set QT_STYLE_OVERRIDE=Fusion
set QTWEBENGINE_CHROMIUM_FLAGS=--no-sandbox
venv\Scripts\python.exe -X faulthandler -m qt_ui.main 2> liberation_crash.log
