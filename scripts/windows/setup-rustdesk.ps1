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

function Invoke-ProcessWithTimeout {
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$RawArguments = "",
        [int]$TimeoutSeconds = 30
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $FilePath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    if ($RawArguments) {
        $psi.Arguments = $RawArguments
    } else {
        foreach ($arg in $Arguments) {
            [void]$psi.ArgumentList.Add($arg)
        }
    }

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    $exited = $proc.WaitForExit($TimeoutSeconds * 1000)
    if (-not $exited) {
        try { $proc.Kill($true) } catch {}
        return [PSCustomObject]@{
            TimedOut = $true
            ExitCode = -1
            StdOut   = ""
            StdErr   = ""
        }
    }

    # Bound pipe drain so detached child processes inheriting handles cannot deadlock us.
    $drainDeadline = [DateTime]::UtcNow.AddMilliseconds(5000)
    foreach ($task in @($stdoutTask, $stderrTask)) {
        if (-not $task.IsCompleted) {
            $remainingMs = [Math]::Max(0, [int](($drainDeadline - [DateTime]::UtcNow).TotalMilliseconds))
            if ($remainingMs -gt 0) {
                try { [void]$task.Wait($remainingMs) } catch {}
            }
        }
    }
    $stdOut = if ($stdoutTask.IsCompletedSuccessfully) { $stdoutTask.Result } else { "" }
    $stdErr = if ($stderrTask.IsCompletedSuccessfully) { $stderrTask.Result } else { "" }

    return [PSCustomObject]@{
        TimedOut = $false
        ExitCode = $proc.ExitCode
        StdOut   = $stdOut
        StdErr   = $stdErr
    }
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
$asset = $release.assets | Where-Object { $_.name -match '^rustdesk-.*-x86_64\.msi$' } | Select-Object -First 1
if (-not $asset) {
    $available = ($release.assets | ForEach-Object { $_.name }) -join ", "
    throw "No Windows x86_64 MSI installer found in RustDesk release '$rdTag'. Available: $available"
}

$runGuid = [guid]::NewGuid().ToString("N")
$tempMsi = Join-Path $env:TEMP "rustdesk-$runGuid.msi"
$msiLog = Join-Path $env:TEMP "rustdesk-$runGuid-msi.log"
try {
    Write-Host "Downloading $($asset.name) (RustDesk $rdTag)..."
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tempMsi -Headers @{ "User-Agent" = "NTSCRT-Hub" } -TimeoutSec 180

    if ($asset.digest -and ([string]$asset.digest).StartsWith("sha256:")) {
        $expectedHash = ([string]$asset.digest).Substring(7).ToLowerInvariant()
        $actualHash = (Get-FileHash -Path $tempMsi -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $expectedHash) {
            throw "SHA256 mismatch for $($asset.name). Expected $expectedHash, got $actualHash."
        }
        Write-Host "SHA256 verified: $actualHash"
    } else {
        Write-Warning "No SHA256 digest provided by GitHub API for $($asset.name); skipping checksum check."
    }

    # Use MSI instead of `rustdesk.exe --silent-install` because the EXE installer
    # spawns a child tray process that makes Wait/CI orchestration hang (rustdesk#16287).
    Write-Host "Installing RustDesk MSI silently..."
    $rawMsiArgs = "/i `"$tempMsi`" /qn /norestart INSTALLFOLDER=`"C:\Program Files\RustDesk`" CREATESTARTMENUSHORTCUTS=`"Y`" CREATEDESKTOPSHORTCUTS=`"Y`" INSTALLPRINTER=`"N`" /l*v `"$msiLog`""
    $msiRes = Invoke-ProcessWithTimeout -FilePath "msiexec.exe" -RawArguments $rawMsiArgs -TimeoutSeconds 180
    if ($msiRes.TimedOut -or ($msiRes.ExitCode -ne 0 -and $msiRes.ExitCode -ne 3010)) {
        if (Test-Path $msiLog) {
            Write-Host "--- msiexec log tail ---"
            Get-Content -Path $msiLog -Tail 40 | Out-Host
        }
        if ($msiRes.TimedOut) {
            throw "msiexec timed out after 180s while installing RustDesk."
        }
        throw "msiexec failed with exit code $($msiRes.ExitCode)."
    }
    Write-Host "MSI installer finished cleanly (exit code $($msiRes.ExitCode))."
} finally {
    if (Test-Path $tempMsi) { Remove-Item -Path $tempMsi -Force -ErrorAction SilentlyContinue }
    if (Test-Path $msiLog) { Remove-Item -Path $msiLog -Force -ErrorAction SilentlyContinue }
}

$rdExe = "C:\Program Files\RustDesk\rustdesk.exe"
for ($i = 0; $i -lt 15; $i++) {
    if (Test-Path $rdExe) { break }
    Start-Sleep -Seconds 2
}
if (-not (Test-Path $rdExe)) {
    throw "RustDesk executable not found at $rdExe after MSI installation."
}

$svc = Get-Service -Name "RustDesk" -ErrorAction SilentlyContinue
if (-not $svc) {
    Write-Host "Installing RustDesk Windows service..."
    $svcRes = Invoke-ProcessWithTimeout -FilePath $rdExe -Arguments @("--install-service") -TimeoutSeconds 30
    if ($svcRes.TimedOut) {
        Write-Warning "rustdesk.exe --install-service timed out; checking service status..."
    }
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
$lastExit = -1
for ($attempt = 1; $attempt -le 3; $attempt++) {
    $pwRes = Invoke-ProcessWithTimeout -FilePath $rdExe -Arguments @("--password", $passwordPlain) -TimeoutSeconds 20
    $lastExit = $pwRes.ExitCode
    if (-not $pwRes.TimedOut -and $pwRes.ExitCode -eq 0) {
        $pwSet = $true
        break
    }
    Write-Host "Attempt $attempt to set password did not succeed (timedOut=$($pwRes.TimedOut), exitCode=$lastExit); retrying..."
    Start-Sleep -Seconds 3
}
if (-not $pwSet) {
    throw "Failed to set RustDesk permanent password (last exit code $lastExit)."
}

Write-Host "Waiting for RustDesk ID registration..."
$rdId = ""
for ($i = 0; $i -lt 20; $i++) {
    $idRes = Invoke-ProcessWithTimeout -FilePath $rdExe -Arguments @("--get-id") -TimeoutSeconds 15
    if (-not $idRes.TimedOut -and $idRes.StdOut) {
        $lines = $idRes.StdOut -split '\r?\n'
        $matchLine = $lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^\d{5,15}$' } | Select-Object -Last 1
        if ($matchLine) {
            $rdId = $matchLine
            break
        }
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
