$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Test-Python311 {
    $launcher = Get-Command "py.exe" -ErrorAction SilentlyContinue
    if (-not $launcher) {
        return $false
    }

    & $launcher.Source -3.11 --version *> $null
    return ($LASTEXITCODE -eq 0)
}

Write-Host "BioToolsKit Dock - Windows installer" -ForegroundColor Green

if (-not (Test-Python311)) {
    $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
    if (-not $winget) {
        throw "Windows Package Manager (winget) was not found. Install App Installer from Microsoft Store, then run this command again."
    }

    Write-Host "Installing Python 3.11..."
    & $winget.Source install --id Python.Python.3.11 --exact --scope user --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) {
        throw "Python 3.11 installation failed with winget exit code $LASTEXITCODE."
    }
}

# Refresh this PowerShell process with the newly registered user/machine PATH.
$machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
$userPath = [Environment]::GetEnvironmentVariable("Path", "User")
$env:Path = @($machinePath, $userPath) -join ";"

# Include the standard per-user Python Launcher location in case PATH has not
# yet been refreshed by the Python installer.
$launcherDirectory = Join-Path $env:LOCALAPPDATA "Programs\Python\Launcher"
if ((Test-Path $launcherDirectory) -and
    (($env:Path -split ";") -notcontains $launcherDirectory)) {
    $env:Path = "$launcherDirectory;$env:Path"
}

if (-not (Test-Python311)) {
    throw "Python 3.11 was installed, but the Python Launcher could not find it. Restart Windows once and run this installer again."
}

$destination = Join-Path $env:USERPROFILE "biotoolskit-dock"
if (Test-Path $destination) {
    throw "The folder '$destination' already exists. This installer is for a new installation; use the Windows update command for an existing installation."
}

$archive = Join-Path $env:TEMP "biotoolskit-dock-main.zip"
$extractDirectory = Join-Path $env:TEMP ("biotoolskit-dock-install-" + [Guid]::NewGuid().ToString("N"))
$sourceUrl = "https://codeload.github.com/BioToolsKit/biotoolskit-dock/zip/refs/heads/main"

try {
    Write-Host "Downloading BioToolsKit Dock..."
    Invoke-WebRequest -UseBasicParsing -Uri $sourceUrl -OutFile $archive

    Expand-Archive -LiteralPath $archive -DestinationPath $extractDirectory -Force
    $sourceDirectory = Join-Path $extractDirectory "biotoolskit-dock-main"
    if (-not (Test-Path (Join-Path $sourceDirectory "setup_windows.bat"))) {
        throw "The downloaded archive is missing setup_windows.bat."
    }

    Move-Item -LiteralPath $sourceDirectory -Destination $destination

    Write-Host "Installing BioToolsKit Dock, chemistry dependencies and AutoDock Vina..."
    Push-Location $destination
    try {
        $commandLine = 'call setup_windows.bat && call .venv\Scripts\activate.bat && biotoolskit-dock --version && biotoolskit-dock check --chemistry'
        & $env:ComSpec /d /c $commandLine
        if ($LASTEXITCODE -ne 0) {
            throw "BioToolsKit Dock setup or verification failed with exit code $LASTEXITCODE."
        }
    }
    finally {
        Pop-Location
    }

    Write-Host ""
    Write-Host "BioToolsKit Dock installation completed successfully." -ForegroundColor Green
    Write-Host "For later sessions, run:"
    Write-Host "  cd /d %USERPROFILE%\biotoolskit-dock"
    Write-Host "  call .venv\Scripts\activate.bat"
    Write-Host "  biotoolskit-dock serve"
}
finally {
    if (Test-Path $archive) {
        Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $extractDirectory) {
        Remove-Item -LiteralPath $extractDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }
}
