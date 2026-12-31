param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot
)

$ErrorActionPreference = "Stop"
$ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path

function Refresh-ProcessPath {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = @($machinePath, $userPath) -join ";"
}

function Get-JavaMajorVersion {
    $java = Get-Command "java.exe" -ErrorAction SilentlyContinue
    if (-not $java) {
        return 0
    }

    $output = (& $java.Source -version 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) {
        return 0
    }

    $match = [regex]::Match($output, '(?im)(?:version\s+"|openjdk\s+)(\d+)')
    if (-not $match.Success) {
        return 0
    }
    return [int]$match.Groups[1].Value
}

function Get-GitBashPath {
    $localAppData = [Environment]::GetEnvironmentVariable("LOCALAPPDATA")
    $candidates = @()

    if ($env:ProgramFiles) {
        $candidates += Join-Path $env:ProgramFiles "Git\bin\bash.exe"
    }
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    if ($programFilesX86) {
        $candidates += Join-Path $programFilesX86 "Git\bin\bash.exe"
    }
    if ($localAppData) {
        $candidates += Join-Path $localAppData "Programs\Git\bin\bash.exe"
        $candidates += Join-Path $localAppData "Git\bin\bash.exe"
    }

    $onPath = Get-Command "bash.exe" -ErrorAction SilentlyContinue
    if ($onPath) {
        $candidates += $onPath.Source
    }

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    return $null
}

function Install-WinGetPackage([string]$PackageId) {
    $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
    if (-not $winget) {
        throw "Windows Package Manager (winget) is unavailable. Install Microsoft App Installer, then rerun this setup."
    }

    Write-Host "Installing $PackageId..."
    & $winget.Source install --id $PackageId --exact --source winget --silent --accept-package-agreements --accept-source-agreements
    if ($LASTEXITCODE -ne 0) {
        throw "$PackageId installation failed with winget exit code $LASTEXITCODE."
    }
    Refresh-ProcessPath
}

$venvCli = Join-Path $ProjectRoot ".venv\Scripts\biotoolskit-dock.exe"
if (-not (Test-Path -LiteralPath $venvCli -PathType Leaf)) {
    throw "BioToolsKit Dock is not installed in $ProjectRoot. Run the first-time Dock installation commands on the page before adding P2Rank."
}

Refresh-ProcessPath

if ((Get-JavaMajorVersion) -lt 17) {
    Install-WinGetPackage "Microsoft.OpenJDK.17"
}
$javaMajor = Get-JavaMajorVersion
if ($javaMajor -lt 17) {
    throw "Java 17 or later was not detected after installation. Restart Windows, confirm java -version, and rerun this setup."
}
Write-Host "Java runtime verified: Java $javaMajor" -ForegroundColor Green

if (-not (Get-GitBashPath)) {
    Install-WinGetPackage "Git.Git"
}
$gitBash = Get-GitBashPath
if (-not $gitBash) {
    throw "Git Bash was not found after installing Git for Windows. Restart Windows and rerun this setup."
}
$gitHome = Split-Path -Parent (Split-Path -Parent $gitBash)
$cygpath = Join-Path $gitHome "usr\bin\cygpath.exe"
if (-not (Test-Path -LiteralPath $cygpath -PathType Leaf)) {
    throw "Git for Windows was found, but cygpath.exe is missing from $gitHome."
}
Write-Host "Git Bash verified: $gitBash" -ForegroundColor Green

Write-Host "Installing P2Rank 2.5.1..."
& $venvCli install-p2rank
if ($LASTEXITCODE -ne 0) {
    throw "P2Rank installation failed with exit code $LASTEXITCODE."
}

Write-Host "Checking the complete P2Rank runtime..."
& $venvCli check --pocket
if ($LASTEXITCODE -ne 0) {
    throw "P2Rank runtime verification failed with exit code $LASTEXITCODE."
}

Write-Host ""
Write-Host "P2Rank is installed and ready on this computer." -ForegroundColor Green
