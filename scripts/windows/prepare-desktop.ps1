param(
    [string]$InstallDir = "C:\NTSCRT"
)

$ErrorActionPreference = "Continue"

# 1. Best-effort: minimize the GitHub runner terminal window (do NOT close it).
try {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace Win32Util {
    public static class WindowHelper {
        public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool EnumWindows(EnumWindowsProc enumProc, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll")]
        public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);

        public static IntPtr[] FindVisibleWindows(string[] titleNeedles) {
            var found = new List<IntPtr>();
            EnumWindows((hWnd, lParam) => {
                if (!IsWindowVisible(hWnd)) return true;
                var sb = new StringBuilder(512);
                GetWindowText(hWnd, sb, sb.Capacity);
                string title = sb.ToString();
                foreach (var needle in titleNeedles) {
                    if (!string.IsNullOrEmpty(title) && title.IndexOf(needle, StringComparison.OrdinalIgnoreCase) >= 0) {
                        found.Add(hWnd);
                        break;
                    }
                }
                return true;
            }, IntPtr.Zero);
            return found.ToArray();
        }
    }
}
'@

    $SW_MINIMIZE = 6
    $minimized = 0
    $handles = [Win32Util.WindowHelper]::FindVisibleWindows(@("GitHub\Host", "hosted-compute-agent", "ProgramData\GitHub"))
    foreach ($hwnd in $handles) {
        [void][Win32Util.WindowHelper]::ShowWindowAsync($hwnd, $SW_MINIMIZE)
        $minimized++
    }
    Write-Host "Minimized $minimized runner terminal window(s)."
} catch {
    Write-Warning "Could not minimize runner terminal window: $($_.Exception.Message)"
}

# 2. Best-effort: launch NTSCRT automatically with DirectX 12 WARP configured.
try {
    $ntscrtExe = Join-Path $InstallDir "ntscrt.exe"
    if (Test-Path $ntscrtExe) {
        $cfgDir = Join-Path $env:LOCALAPPDATA "NTSCRT"
        if (-not (Test-Path $cfgDir)) {
            New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null
        }
        $gfxFile = Join-Path $cfgDir "graphics.txt"
        if (-not (Test-Path $gfxFile)) {
            Set-Content -Path $gfxFile -Value "dx12" -Encoding ASCII
        }

        $env:NTSCRT_BACKEND = "dx12"
        $env:WGPU_BACKEND = "dx12"

        if (-not (Get-Process -Name "ntscrt" -ErrorAction SilentlyContinue)) {
            Start-Process -FilePath $ntscrtExe -WorkingDirectory $InstallDir | Out-Null
            Start-Sleep -Seconds 3
        }

        if (Get-Process -Name "ntscrt" -ErrorAction SilentlyContinue) {
            Write-Host "NTSCRT launched automatically."
        } else {
            Write-Warning "NTSCRT did not stay running after auto-launch; use the Desktop shortcut manually."
        }
    } else {
        Write-Warning "NTSCRT executable not found at $ntscrtExe."
    }
} catch {
    Write-Warning "Could not auto-launch NTSCRT: $($_.Exception.Message)"
}
