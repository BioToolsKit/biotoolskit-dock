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


Write-Host "BioToolsKit Dock - Windows installer" -ForegroundColor Green

if (-not (Test-Python311)) {
    $winget = Get-Command "winget.exe" -ErrorAction SilentlyContinue
    if (-not $winget) {
        throw "Windows Package Manager (winget) was not found. Install App Installer from Microsoft Store, then run this command again."
    }

    Write-Host "Installing Python 3.11..."
    & $winget.Source install --id Python.Python.3.11 --exact --source winget --scope user --accept-package-agreements --accept-source-agreements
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
    & $winget.Source install --id Microsoft.OpenJDK.17 --exact --source winget --accept-package-agreements --accept-source-agreements --silent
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
Write-Host "Java runtime: Java $javaMajor (P2Rank prerequisite ready)." -ForegroundColor Green
$javaVersionPath = if ($script:BioToolsKitJavaPath) { $script:BioToolsKitJavaPath } else { (Get-Command "java.exe" -ErrorAction Stop).Source }
$javaStdoutPath = Join-Path $env:TEMP ("biotoolskit-java-verify-out-" + [Guid]::NewGuid().ToString("N") + ".txt")
$javaStderrPath = Join-Path $env:TEMP ("biotoolskit-java-verify-err-" + [Guid]::NewGuid().ToString("N") + ".txt")
try {
    $javaProcess = Start-Process -FilePath $javaVersionPath -ArgumentList "-version" -NoNewWindow -Wait -PassThru -RedirectStandardOutput $javaStdoutPath -RedirectStandardError $javaStderrPath
    if ($javaProcess.ExitCode -ne 0) {
        throw "Java 17+ was detected but the java -version verification command failed with exit code $($javaProcess.ExitCode)."
    }
    $javaVersionOutput = ""
    if (Test-Path -LiteralPath $javaStderrPath) { $javaVersionOutput += Get-Content -LiteralPath $javaStderrPath -Raw }
    if (Test-Path -LiteralPath $javaStdoutPath) { $javaVersionOutput += Get-Content -LiteralPath $javaStdoutPath -Raw }
    Write-Host $javaVersionOutput.Trim()
}
finally {
    Remove-Item -LiteralPath $javaStdoutPath, $javaStderrPath -Force -ErrorAction SilentlyContinue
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
        $commandLine = 'call setup_windows.bat && call .venv\Scripts\activate.bat && biotoolskit-dock --version && biotoolskit-dock check --chemistry --structure --pocket'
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
