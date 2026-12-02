@echo off
cd /d "%~dp0"
start "" "http://localhost:8090/epra_coal_app.html"
py -m uvicorn main:app --host 0.0.0.0 --port 8090 --reload
pause