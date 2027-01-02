$ErrorActionPreference = "Stop"

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$archivePath = Join-Path $env:TEMP "biotoolskit-dock-main-update.zip"
$extractPath = Join-Path $env:TEMP ("biotoolskit-dock-update-" + [Guid]::NewGuid().ToString("N"))
$sourceUrl = "https://codeload.github.com/BioToolsKit/biotoolskit-dock/zip/refs/heads/main"

if (-not (Test-Path -LiteralPath (Join-Path $repositoryRoot "pyproject.toml") -PathType Leaf) -or
    -not (Test-Path -LiteralPath (Join-Path $repositoryRoot "setup_windows.bat") -PathType Leaf)) {
    throw "This folder is not an existing BioToolsKit Dock installation: $repositoryRoot. Do not run the update script from Downloads or your user home folder. Run install_windows.ps1 for a first-time installation, or run update_windows.bat from the existing Dock installation folder."
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Write-Host "Downloading the latest BioToolsKit Dock source..."
    Invoke-WebRequest -UseBasicParsing -Uri $sourceUrl -OutFile $archivePath

    Expand-Archive -LiteralPath $archivePath -DestinationPath $extractPath -Force
    $sourceRoot = Join-Path $extractPath "biotoolskit-dock-main"
    if (-not (Test-Path (Join-Path $sourceRoot "pyproject.toml"))) {
        throw "The downloaded archive does not contain a valid BioToolsKit Dock project."
    }

    Write-Host "Updating application files in: $repositoryRoot"
    $robocopy = Join-Path $env:SystemRoot "System32\robocopy.exe"
    $robocopyArguments = @(
        $sourceRoot,
        $repositoryRoot,
        "/E",
        "/XD",
        (Join-Path $repositoryRoot ".venv"),
        (Join-Path $repositoryRoot ".git"),
        "/R:2",
        "/W:1",
        "/NFL",
        "/NDL",
        "/NJH",
        "/NJS",
        "/NP"
    )
    & $robocopy @robocopyArguments
    if ($LASTEXITCODE -ge 8) {
        throw "Robocopy failed with exit code $LASTEXITCODE."
    }

    Write-Host "Source files updated. The existing virtual environment was preserved."
}
catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
finally {
    if (Test-Path $archivePath) {
        Remove-Item -LiteralPath $archivePath -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path $extractPath) {
        Remove-Item -LiteralPath $extractPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}
