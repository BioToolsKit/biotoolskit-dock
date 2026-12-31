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

function Get-JavaMajorVersion {
    $java = Get-Command "java.exe" -ErrorAction SilentlyContinue
    if (-not $java) {
        return 0
    }

    $output = (& $java.Source -version 2>&1 | Out-String)
    $javaExitCode = $LASTEXITCODE
    if ($javaExitCode -ne 0) {
        return 0
    }

    $match = [regex]::Match($output, '(?im)(?:version\s+"|openjdk\s+)(\d+)')
    if (-not $match.Success) {
        return 0
    }

    return [int]$match.Groups[1].Value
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

# P2Rank is optional, but its Java runtime is included in the first Dock setup
# so the optional pocket-prediction add-on can be installed without a second
# system prerequisite. The 276 MiB P2Rank archive is still downloaded only
# when the user explicitly runs biotoolskit-dock install-p2rank.
$javaMajor = Get-JavaMajorVersion
if ($javaMajor -lt 17) {
    $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
    if (-not $winget) {
        throw "P2Rank requires Java 17 or later. Install Microsoft OpenJDK 17 with winget (winget install --id Microsoft.OpenJDK.17 --exact), then run this installer again."
    }

    Write-Host "Installing Microsoft OpenJDK 17 for P2Rank compatibility..."
    & $winget.Source install --id Microsoft.OpenJDK.17 --exact --accept-package-agreements --accept-source-agreements --silent
    if ($LASTEXITCODE -ne 0) {
        throw "Microsoft OpenJDK 17 installation failed with winget exit code $LASTEXITCODE."
    }

    # Make the newly installed Java runtime visible to the setup process.
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = @($machinePath, $userPath) -join ";"
    $javaMajor = Get-JavaMajorVersion
}

if ($javaMajor -lt 17) {
    throw "Java 17 or later was not detected after installation. Open a new terminal, confirm java -version, and rerun this installer."
}
Write-Host "Java runtime: Java $javaMajor (P2Rank prerequisite ready)." -ForegroundColor Green
$javaCommand = Get-Command "java.exe" -ErrorAction Stop
$javaVersionOutput = (& $javaCommand.Source -version 2>&1 | Out-String).Trim()
if ($LASTEXITCODE -ne 0) {
    throw "Java 17+ was detected but the java -version verification command failed."
}
Write-Host $javaVersionOutput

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
