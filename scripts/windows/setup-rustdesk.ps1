param(
    [string]$InstallDir = "C:\NTSCRT"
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

$passwordPlain = $env:RUSTDESK_PASSWORD
if ([string]::IsNullOrEmpty($passwordPlain)) {
    throw "RUSTDESK_PASSWORD environment variable is empty. Set the RUSTDESK_PASSWORD GitHub Secret."
}
if ($passwordPlain.Length -lt 12) {
    throw "RUSTDESK_PASSWORD must be at least 12 characters long (recommended because this repository is public)."
}

Write-Host "Fetching latest RustDesk release metadata..."
$release = Invoke-GitHubApi -Uri "https://api.github.com/repos/rustdesk/rustdesk/releases/latest"
$rdTag = [string]$release.tag_name
$asset = $release.assets | Where-Object { $_.name -match '^rustdesk-.*-x86_64\.exe$' } | Select-Object -First 1
if (-not $asset) {
    $available = ($release.assets | ForEach-Object { $_.name }) -join ", "
    throw "No Windows x86_64 installer found in RustDesk release '$rdTag'. Available: $available"
}

$tempExe = Join-Path $env:TEMP ("rustdesk-" + [guid]::NewGuid().ToString("N") + ".exe")
try {
    Write-Host "Downloading $($asset.name) (RustDesk $rdTag)..."
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tempExe -Headers @{ "User-Agent" = "NTSCRT-Hub" } -TimeoutSec 300

    if ($asset.digest -and ([string]$asset.digest).StartsWith("sha256:")) {
        $expectedHash = ([string]$asset.digest).Substring(7).ToLowerInvariant()
        $actualHash = (Get-FileHash -Path $tempExe -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $expectedHash) {
            throw "SHA256 mismatch for $($asset.name). Expected $expectedHash, got $actualHash."
        }
        Write-Host "SHA256 verified: $actualHash"
    } else {
        Write-Warning "No SHA256 digest provided by GitHub API for $($asset.name); skipping checksum check."
    }

    Write-Host "Installing RustDesk silently..."
    $proc = Start-Process -FilePath $tempExe -ArgumentList "--silent-install" -Wait -PassThru
    Write-Host "Installer exited with code $($proc.ExitCode)."
} finally {
    if (Test-Path $tempExe) {
        Remove-Item -Path $tempExe -Force -ErrorAction SilentlyContinue
    }
}

$rdExe = "C:\Program Files\RustDesk\rustdesk.exe"
for ($i = 0; $i -lt 15; $i++) {
    if (Test-Path $rdExe) { break }
    Start-Sleep -Seconds 2
}
if (-not (Test-Path $rdExe)) {
    throw "RustDesk executable not found at $rdExe after installation."
}

$svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "Installing RustDesk Windows service..."
    & $rdExe --install-service | Out-Null
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Seconds 2
        $svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
        if ($svc) { break }
    }
}
if (-not $svc) {
    throw "RustDesk Windows service could not be installed."
}
if ($svc.Status -ne "Running") {
    Start-Service -Name "RustDesk"
    $svc.WaitForStatus("Running", [TimeSpan]::FromSeconds(30))
}

Start-Sleep -Seconds 3

Write-Host "Setting permanent RustDesk password from secret..."
$pwSet = $false
for ($attempt = 1; $attempt -le 3; $attempt++) {
    & $rdExe --password $passwordPlain *> $null
    if ($LASTEXITCODE -eq 0) {
        $pwSet = $true
        break
    }
    Start-Sleep -Seconds 3
}
if (-not $pwSet) {
    throw "Failed to set RustDesk permanent password (exit code $LASTEXITCODE)."
}

Write-Host "Waiting for RustDesk ID registration..."
$rdId = ""
for ($i = 0; $i -lt 20; $i++) {
    $lines = (& $rdExe --get-id 2>$null | Out-String) -split '\r?\n'
    $matchLine = $lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d{5,15}$' } | Select-Object -Last 1
    if ($matchLine) {
        $rdId = $matchLine
        break
    }
    Start-Sleep -Seconds 3
}
if (-not $rdId) {
    throw "Could not retrieve a valid numeric RustDesk ID within timeout."
}

$sessionNote = @"
NTSCRT Temporary GitHub-Hosted Windows Session (RustDesk)
=========================================================
- Double-click "NTSCRT" on the Desktop to launch the app.
- Rendering uses DirectX 12 on Microsoft WARP (CPU software GPU), so heavy
  CRT shaders (like crt-royale) and live video playback will be slower than
  on a physical GPU.
- Put input files in:   $InstallDir\Media
- Save exports to:      $InstallDir\Exports
  (Exports are ONLY uploaded as a workflow artifact if upload_exports=true.)
- Use "NTSCRT CLI" for ntscrt-cli.exe commands.
- Double-click "Stop Runner Session" when you are done to end the job cleanly.
- All files on this VM are permanently deleted when the job stops.
"@
Set-Content -Path "C:\Users\Public\Desktop\SESSION-INFO.txt" -Value $sessionNote -Encoding UTF8

if ($env:GITHUB_OUTPUT) {
    "rustdesk_id=$rdId" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "rustdesk_version=$rdTag" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
}

Write-Host "RustDesk $rdTag ready (ID: $rdId)."
