param(
    [string]$Username = "ntscrt",
    [string]$InstallDir = "C:\NTSCRT"
)

$ErrorActionPreference = "Stop"

$trimmedUser = $Username.Trim()
if ($trimmedUser -notmatch '^[A-Za-z0-9._-]{1,20}$') {
    throw "Invalid RDP username '$trimmedUser'. Use 1-20 characters: letters, digits, dot, underscore, or hyphen."
}

$passwordPlain = $env:RDP_PASSWORD
if ([string]::IsNullOrEmpty($passwordPlain)) {
    throw "RDP_PASSWORD environment variable is empty. Set the RDP_PASSWORD GitHub Secret."
}
if ($passwordPlain.Length -lt 12) {
    throw "RDP_PASSWORD must be at least 12 characters long (and meet Windows Server complexity rules)."
}

$securePassword = ConvertTo-SecureString -String $passwordPlain -AsPlainText -Force
$grantAdmin = ($env:RDP_GRANT_ADMIN -eq "true")

$existing = Get-LocalUser -Name $trimmedUser -ErrorAction SilentlyContinue
if ($existing) {
    Write-Host "Updating existing local user '$trimmedUser' ..."
    Set-LocalUser -Name $trimmedUser -Password $securePassword -PasswordNeverExpires $true -AccountNeverExpires
    Enable-LocalUser -Name $trimmedUser
} else {
    Write-Host "Creating local user '$trimmedUser' ..."
    New-LocalUser -Name $trimmedUser -Password $securePassword -FullName "NTSCRT Remote User" -Description "Temporary RDP account for NTSCRT session" -PasswordNeverExpires -AccountNeverExpires | Out-Null
}

# Add to Remote Desktop Users via well-known SID (locale independent).
$rdpGroup = Get-LocalGroup -SID "S-1-5-32-555"
if (-not (Get-LocalGroupMember -Group $rdpGroup -Member $trimmedUser -ErrorAction SilentlyContinue)) {
    Add-LocalGroupMember -Group $rdpGroup -Member $trimmedUser
}

if ($grantAdmin) {
    Write-Warning "Granting local Administrators membership to '$trimmedUser' (requested via grant_admin=true)."
    $adminGroup = Get-LocalGroup -SID "S-1-5-32-544"
    if (-not (Get-LocalGroupMember -Group $adminGroup -Member $trimmedUser -ErrorAction SilentlyContinue)) {
        Add-LocalGroupMember -Group $adminGroup -Member $trimmedUser
    }
}

# Allow the RDP user to save media/exports and trigger graceful stop inside C:\NTSCRT.
if (Test-Path $InstallDir) {
    & icacls $InstallDir /grant "${trimmedUser}:(OI)(CI)M" /T /C /Q | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "icacls failed with exit code $LASTEXITCODE for $InstallDir"
    }
}

# Enable Remote Desktop with Network Level Authentication (NLA).
Set-ItemProperty -Path "HKLM:\System\CurrentControlSet\Control\Terminal Server" -Name "fDenyTSConnections" -Value 0 -Type DWord -Force
Set-ItemProperty -Path "HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp" -Name "UserAuthentication" -Value 1 -Type DWord -Force

# Disable broad built-in RDP rules and allow TCP 3389 strictly from Tailscale CGNAT range (100.64.0.0/10).
Get-NetFirewallRule -DisplayGroup "Remote Desktop" -ErrorAction SilentlyContinue | Disable-NetFirewallRule -ErrorAction SilentlyContinue | Out-Null
Get-NetFirewallRule -Name "NTSCRT-RDP-Tailscale" -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue
New-NetFirewallRule `
    -Name "NTSCRT-RDP-Tailscale" `
    -DisplayName "NTSCRT RDP (Tailscale only)" `
    -Direction Inbound `
    -Protocol TCP `
    -LocalPort 3389 `
    -RemoteAddress "100.64.0.0/10" `
    -Profile Any `
    -Action Allow | Out-Null

Set-Service -Name "TermService" -StartupType Automatic
$termSvc = Get-Service -Name "TermService"
if ($termSvc.Status -ne "Running") {
    Start-Service -Name "TermService"
    $termSvc.WaitForStatus("Running", [TimeSpan]::FromSeconds(30))
}

# Locate tailscale.exe and wait briefly for Tailscale IPv4.
$tsExe = Get-Command tailscale.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
if (-not $tsExe) {
    $tsExe = "C:\Program Files\Tailscale\tailscale.exe"
}
if (-not (Test-Path $tsExe)) {
    throw "tailscale.exe not found. Ensure tailscale/github-action succeeded."
}

$tsIp = ""
for ($i = 0; $i -lt 12; $i++) {
    $candidate = (& $tsExe ip -4 2>$null | Select-Object -First 1)
    if ($candidate -and $candidate.Trim() -match '^100\.\d+\.\d+\.\d+$') {
        $tsIp = $candidate.Trim()
        break
    }
    Start-Sleep -Seconds 3
}
if (-not $tsIp) {
    throw "Could not obtain a Tailscale IPv4 address."
}

# Verify RDP TCP port 3389 is actually listening (restart TermService once if needed).
$listening = Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction SilentlyContinue
if (-not $listening) {
    Write-Host "TCP 3389 not listening yet; restarting TermService..."
    Restart-Service -Name "TermService" -Force
    Start-Sleep -Seconds 3
    $listening = Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction SilentlyContinue
}
if (-not $listening) {
    throw "TermService is running, but TCP port 3389 is not listening."
}

# Drop a non-secret README on Public Desktop.
$sessionNote = @"
NTSCRT Temporary GitHub-Hosted Windows Session
==============================================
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

$tsDns = ""
try {
    $statusJson = & $tsExe status --json 2>$null | ConvertFrom-Json
    if ($statusJson.Self -and $statusJson.Self.DNSName) {
        $tsDns = ([string]$statusJson.Self.DNSName).TrimEnd(".")
    }
} catch {
    $tsDns = ""
}

if ($env:GITHUB_OUTPUT) {
    "tailscale_ip=$tsIp" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "tailscale_dns=$tsDns" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
    "rdp_user=$trimmedUser" | Out-File -FilePath $env:GITHUB_OUTPUT -Append -Encoding utf8
}

Write-Host "RDP enabled (NLA=on, firewall scoped to 100.64.0.0/10) on ${tsIp}:3389 for user '$trimmedUser'."
