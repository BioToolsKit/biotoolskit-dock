@echo off
cd /d "%~dp0"

echo ==========================================
echo BioToolsKit Dock - Windows setup
echo ==========================================

where py >nul 2>&1
if errorlevel 1 (
    echo ERROR: The Windows Python Launcher was not found.
    echo Install 64-bit CPython 3.11 and the Python Launcher, then retry.
    exit /b 1
)

if not exist ".venv\Scripts\python.exe" (
    echo Creating Python 3.11 virtual environment...
    py -3.11 -m venv .venv
    if errorlevel 1 (
        echo ERROR: Could not create the Python 3.11 environment.
        exit /b 1
    )
)

call ".venv\Scripts\activate.bat"
if errorlevel 1 (
    echo ERROR: Could not activate the virtual environment.
    exit /b 1
)

echo Installing BioToolsKit and chemistry dependencies...
python -m pip install --upgrade pip
if errorlevel 1 exit /b 1

python -m pip install -e ".[chemistry]"
if errorlevel 1 exit /b 1

rem Clear any stale path override from an earlier manual setup.
set "BIOTOOLSKIT_VINA_BIN="

echo Installing the official AutoDock Vina Windows executable...
biotoolskit-dock install-vina
if errorlevel 1 exit /b 1

echo Installing structure-repair and ligand-state tools...
call setup_structure_preparation.bat
if errorlevel 1 (
    echo ERROR: PDBFixer/OpenMM/MolScrub installation failed.
    echo The core Dock installation is present, but structure repair will remain unavailable.
    exit /b 1
)

echo Installing P2Rank 2.5.1 for pocket prediction...
biotoolskit-dock install-p2rank --timeout 300
if errorlevel 1 (
    echo ERROR: P2Rank could not be installed or its Java runtime did not pass verification.
    exit /b 1
)

echo Verifying BioToolsKit, RDKit, Meeko, Vina, structure tools and P2Rank...
biotoolskit-dock check --chemistry --structure --pocket
if errorlevel 1 exit /b 1

echo.
echo BioToolsKit Dock setup completed successfully.
echo Start a new Command Prompt and activate the environment with:
echo   cd /d "%~dp0"
echo   call .venv\Scripts\activate.bat
echo.
