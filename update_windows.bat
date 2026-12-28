@echo off
setlocal
cd /d "%~dp0"

echo ==========================================
echo BioToolsKit Dock - update
echo ==========================================

if not exist "scripts\update_windows.ps1" (
    echo ERROR: The Windows update script is missing.
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -File "scripts\update_windows.ps1"
if errorlevel 1 (
    echo ERROR: Could not download or update the latest source files.
    exit /b 1
)

echo.
echo Reinstalling the current package and checking dependencies...
call setup_windows.bat
if errorlevel 1 (
    echo ERROR: The package update or verification failed.
    exit /b 1
)

echo.
echo Installed version:
biotoolskit-dock --version
echo.
echo Update completed. Start the local service with:
echo   cd /d "%~dp0"
echo   call .venv\Scripts\activate.bat
echo   biotoolskit-dock serve
