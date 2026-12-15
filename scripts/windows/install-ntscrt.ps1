param(
    [string]$Version = "latest",
    [string]$InstallDir = "C:\NTSCRT",
    [string]$MediaUrl = ""
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Invoke-GitHubApi {
    param([string]$Uri)

    $baseHeaders = @{
        "Accept"     = "application/vnd.github+json"
        "User-Agent" = "NTSCRT-Hub"
    }

    if ($env:GITHUB_TOKEN) {
        $authHeaders = $baseHeaders.Clone()
        $authHeaders["Authorization"] = "Bearer $($env:GITHUB_TOKEN)"
        try {
            return Invoke-RestMethod -Uri $Uri -Headers $authHeaders -TimeoutSec 60
        } catch {
            $statusCode = $null
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
                $statusCode = [int]$_.Exception.Response.StatusCode
            }
            if ($statusCode -eq 401 -or $statusCode -eq 403) {
                Write-Host "Token request returned HTTP $statusCode; retrying unauthenticated..."
            } else {
                throw
            }
        }
    }

    return Invoke-RestMethod -Uri $Uri -Headers $baseHeaders -TimeoutSec 60
}

function Get-SafeFileName {
    param([string]$Url)

    $parsed = [System.Uri]$Url
    if ($parsed.Scheme -ne "https" -and $parsed.Scheme -ne "http") {
        throw "Media URL must use http:// or https:// scheme."
    }

    $name = [System.IO.Path]::GetFileName($parsed.AbsolutePath)
    if ([string]::IsNullOrWhiteSpace($name)) {
        $name = "media-file"
    }
    foreach ($c in [System.IO.Path]::GetInvalidFileNameChars()) {
        $name = $name.Replace($c, "_")
    }
    return $name
}

$trimmedVersion = $Version.Trim()
if ([string]::IsNullOrWhiteSpace($trimmedVersion)) {
    $trimmedVersion = "latest"
}

if ($trimmedVersion -eq "latest") {
    $apiUrl = "https://api.github.com/repos/finnmckenty/NTSCRT/releases/latest"
} else {
    if ($trimmedVersion -notmatch '^[A-Za-z0-9._-]+$') {
        throw "Invalid NTSCRT version tag: '$trimmedVersion'."
    }
    $apiUrl = "https://api.github.com/repos/finnmckenty/NTSCRT/releases/tags/$trimmedVersion"
}

Write-Host "Fetching release metadata from $apiUrl ..."
$release = Invoke-GitHubApi -Uri $apiUrl
$tagName = [string]$release.tag_name
Write-Host "Selected NTSCRT release: $tagName"

$asset = $release.assets | Where-Object { $_.name -match '^NTSCRT-.*-windows-x64\.zip$' } | Select-Object -First 1
if (-not $asset) {
    $available = ($release.assets | ForEach-Object { $_.name }) -join ", "
    throw "No Windows x64 zip asset found in release '$tagName'. Available assets: $available"
}

$tempZip = Join-Path $env:TEMP ("ntscrt-" + [guid]::NewGuid().ToString("N") + ".zip")
$tempExtract = Join-Path $env:TEMP ("ntscrt-extract-" + [guid]::NewGuid().ToString("N"))

try {
    Write-Host "Downloading $($asset.name) ..."
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tempZip -Headers @{ "User-Agent" = "NTSCRT-Hub" } -TimeoutSec 300

    if ($asset.digest -and ([string]$asset.digest).StartsWith("sha256:")) {
        $expectedHash = ([string]$asset.digest).Substring(7).ToLowerInvariant()
        $actualHash = (Get-FileHash -Path $tempZip -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $expectedHash) {
            throw "SHA256 mismatch for $($asset.name). Expected $expectedHash, got $actualHash."
        }
        Write-Host "SHA256 verified: $actualHash"
    } else {
        Write-Warning "No SHA256 digest provided by GitHub API for $($asset.name); skipping checksum check."
    }

    New-Item -ItemType Directory -Path $tempExtract -Force | Out-Null
    Expand-Archive -Path $tempZip -DestinationPath $tempExtract -Force

    # Locate folder containing ntscrt.exe (supports both NTSCRT/ntscrt.exe and flat zip layouts).
    $exeFile = Get-ChildItem -Path $tempExtract -Filter "ntscrt.exe" -Recurse | Select-Object -First 1
    if (-not $exeFile) {
        throw "Could not locate ntscrt.exe inside $($asset.name)."
    }

    if (Test-Path $InstallDir) {
        Remove-Item -Path $InstallDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    Copy-Item -Path (Join-Path $exeFile.Directory.FullName "*") -Destination $InstallDir -Recurse -Force
} finally {
    if (Test-Path $tempZip) { Remove-Item -Path $tempZip -Force -ErrorAction SilentlyContinue }
    if (Test-Path $tempExtract) { Remove-Item -Path $tempExtract -Recurse -Force -ErrorAction SilentlyContinue }
}

foreach ($required in @("ntscrt.exe", "ntscrt-cli.exe", "shaders", "presets")) {
    $reqPath = Join-Path $InstallDir $required
    if (-not (Test-Path $reqPath)) {
        throw "Installed package is missing required item: $reqPath"
    }
}

$mediaDir = Join-Path $InstallDir "Media"
$exportsDir = Join-Path $InstallDir "Exports"
New-Item -ItemType Directory -Path $mediaDir -Force | Out-Null
New-Item -ItemType Directory -Path $exportsDir -Force | Out-Null

# Optional sample media preload.
$trimmedMediaUrl = $MediaUrl.Trim()
if (-not [string]::IsNullOrWhiteSpace($trimmedMediaUrl)) {
    $fileName = Get-SafeFileName -Url $trimmedMediaUrl
    $mediaPath = Join-Path $mediaDir $fileName
    Write-Host "Downloading optional media to $mediaPath ..."
    Invoke-WebRequest -Uri $trimmedMediaUrl -OutFile $mediaPath -TimeoutSec 180
}

# GitHub-hosted Windows runners have no physical GPU; force DirectX 12 (WARP software rasterizer).
[Environment]::SetEnvironmentVariable("NTSCRT_BACKEND", "dx12", "Machine")
[Environment]::SetEnvironmentVariable("WGPU_BACKEND", "dx12", "Machine")
$env:NTSCRT_BACKEND = "dx12"
$env:WGPU_BACKEND = "dx12"

$currentMachinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
if ($currentMachinePath -notlike "*$InstallDir*") {
    [Environment]::SetEnvironmentVariable("Path", "$currentMachinePath;$InstallDir", "Machine")
}

function Write-CmdFile {
    param([string]$Path, [string]$Content)
    $crlf = ($Content -replace "`r`n", "`n") -replace "`n", "`r`n"
    [System.IO.File]::WriteAllText($Path, $crlf, [System.Text.Encoding]::ASCII)
}

# Launcher script ensures %LOCALAPPDATA%\NTSCRT\graphics.txt is set to dx12 for whichever user logs in.
$launchCmd = @"
@echo off
setlocal
set "NTSCRT_BACKEND=dx12"
set "WGPU_BACKEND=dx12"
if not exist "%LOCALAPPDATA%\NTSCRT" mkdir "%LOCALAPPDATA%\NTSCRT"
if not exist "%LOCALAPPDATA%\NTSCRT\graphics.txt" echo dx12>"%LOCALAPPDATA%\NTSCRT\graphics.txt"
start "" /D "$InstallDir" "$InstallDir\ntscrt.exe"
"@
Write-CmdFile -Path (Join-Path $InstallDir "Launch-NTSCRT.cmd") -Content $launchCmd

$cliCmd = @"
@echo off
set "NTSCRT_BACKEND=dx12"
set "WGPU_BACKEND=dx12"
set "PATH=$InstallDir;%PATH%"
cd /d "$InstallDir"
echo NTSCRT CLI ready (DirectX 12 WARP software mode).
echo Example: ntscrt-cli render Media\input.mp4 -o Exports\out.mp4 --look "90s VHS bootleg"
echo Run "ntscrt-cli help" to see all flags.
echo.
cmd /k
"@
Write-CmdFile -Path (Join-Path $InstallDir "Open-CLI.cmd") -Content $cliCmd

$stopCmd = @"
@echo off
setlocal
echo This will end the current GitHub Actions session and destroy this temporary runner.
choice /C YN /M "Stop this session now"
if errorlevel 2 exit /b 0
echo stop>"$InstallDir\.stop-session"
echo Stop signal sent. The runner will shut down within ~15 seconds.
timeout /t 5
"@
Write-CmdFile -Path (Join-Path $InstallDir "Stop-Session.cmd") -Content $stopCmd

# Public desktop shortcuts (available automatically to the RDP user on first login).
$publicDesktop = "C:\Users\Public\Desktop"
$shell = New-Object -ComObject WScript.Shell

$ntscrtShortcut = $shell.CreateShortcut((Join-Path $publicDesktop "NTSCRT.lnk"))
$ntscrtShortcut.TargetPath = Join-Path $InstallDir "Launch-NTSCRT.cmd"
$ntscrtShortcut.WorkingDirectory = $InstallDir
$ntscrtShortcut.IconLocation = (Join-Path $InstallDir "ntscrt.exe") + ",0"
$ntscrtShortcut.Description = "Launch NTSCRT (DirectX 12 WARP)"
$ntscrtShortcut.Save()

$cliShortcut = $shell.CreateShortcut((Join-Path $publicDesktop "NTSCRT CLI.lnk"))
$cliShortcut.TargetPath = Join-Path $InstallDir "Open-CLI.cmd"
$cliShortcut.WorkingDirectory = $InstallDir
$cliShortcut.Description = "Open terminal with ntscrt-cli"
$cliShortcut.Save()

$exportsShortcut = $shell.CreateShortcut((Join-Path $publicDesktop "NTSCRT Exports.lnk"))
$exportsShortcut.TargetPath = $exportsDir
$exportsShortcut.Description = "Folder for exported files"
$exportsShortcut.Save()

$stopShortcut = $shell.CreateShortcut((Join-Path $publicDesktop "Stop Runner Session.lnk"))
$stopShortcut.TargetPath = Join-Path $InstallDir "Stop-Session.cmd"
$stopShortcut.WorkingDirectory = $InstallDir
$stopShortcut.Description = "Gracefully stop the GitHub Actions session"
$stopShortcut.Save()

# Smoke test CLI binary.
Write-Host "Verifying ntscrt-cli.exe ..."
$cliHelp = & (Join-Path $InstallDir "ntscrt-cli.exe") help 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "ntscrt-cli.exe help failed with exit code $LASTEXITCODE"
}
Write-Host ($cliHelp | Select-Object -First 3 | Out-String).Trim()

if ($env:GITHUB_OUTPUT) {
    "tag=$tagName" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "asset=$($asset.name)" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
}

Write-Host "NTSCRT $tagName installed successfully to $InstallDir."
