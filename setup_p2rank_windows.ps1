param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot
)

$ErrorActionPreference = "Stop"
if (-not (Test-Path -LiteralPath $ProjectRoot -PathType Container)) {
    throw "Dock project folder was not found: $ProjectRoot. Run the first-time Windows installer and wait for it to finish before installing P2Rank."
}
$ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path

function Refresh-ProcessPath {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = @($machinePath, $userPath) -join ";"
}

function Get-JavaMajorVersion {
    $javaCandidates = @()
    $javaCommand = Get-Command "java.exe" -ErrorAction SilentlyContinue
    if ($javaCommand) {
        $javaCandidates += $javaCommand.Source
    }

    # Winget can install Microsoft OpenJDK without updating the PATH of the
    # PowerShell process that launched it. Search its standard install roots
    # as well, and prefer a Java 17+ runtime over an older PATH entry.
    $javaRoots = @()
    if ($env:ProgramFiles) {
        $javaRoots += (Join-Path $env:ProgramFiles "Microsoft")
    }
    if ($env:LOCALAPPDATA) {
        $javaRoots += (Join-Path $env:LOCALAPPDATA "Programs\Microsoft")
    }
    foreach ($root in $javaRoots) {
        if (Test-Path -LiteralPath $root -PathType Container) {
            $javaCandidates += Get-ChildItem -LiteralPath $root -Directory -Filter "jdk-17*" -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending |
                ForEach-Object { Join-Path $_.FullName "bin\java.exe" }
        }
    }

    $javaCandidates = @($javaCandidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -Unique)
    $bestMajor = 0
    foreach ($javaPath in $javaCandidates) {
        $stdoutPath = Join-Path $env:TEMP ("biotoolskit-java-out-" + [Guid]::NewGuid().ToString("N") + ".txt")
        $stderrPath = Join-Path $env:TEMP ("biotoolskit-java-err-" + [Guid]::NewGuid().ToString("N") + ".txt")
        try {
            # java -version writes to stderr. Start-Process redirects the native
            # stream to a file, avoiding Windows PowerShell 5's NativeCommandError
            # behaviour when $ErrorActionPreference is Stop.
            $process = Start-Process -FilePath $javaPath -ArgumentList "-version" -NoNewWindow -Wait -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
            $output = ""
            if (Test-Path -LiteralPath $stderrPath) {
                $output += Get-Content -LiteralPath $stderrPath -Raw
            }
            if (Test-Path -LiteralPath $stdoutPath) {
                $output += Get-Content -LiteralPath $stdoutPath -Raw
            }
            $match = [regex]::Match($output, '(?im)(?:version\s+"|openjdk\s+)(\d+)')
            if ($process.ExitCode -eq 0 -and $match.Success) {
                $major = [int]$match.Groups[1].Value
                if ($major -gt $bestMajor) {
                    $bestMajor = $major
                    $script:BioToolsKitJavaPath = $javaPath
                }
            }
        }
        finally {
            Remove-Item -LiteralPath $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
        }
    }

    return $bestMajor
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
    if ($script:BioToolsKitJavaPath) {
        $javaBin = Split-Path -Parent $script:BioToolsKitJavaPath
        $javaHome = Split-Path -Parent $javaBin
        $env:JAVA_HOME = $javaHome
        $env:Path = "$javaBin;$env:Path"

        # Persist the verified runtime for newly opened terminals and the Dock service.
        [Environment]::SetEnvironmentVariable("JAVA_HOME", $javaHome, "User")
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        if (($userPath -split ";") -notcontains $javaBin) {
            [Environment]::SetEnvironmentVariable("Path", "$javaBin;$userPath", "User")
        }
    }
Write-Host "Java runtime verified: Java $javaMajor. P2Rank will use this Java directly; Git Bash is not required." -ForegroundColor Green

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
