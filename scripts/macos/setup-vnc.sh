#!/usr/bin/env bash
set -euo pipefail

TARGET_USER="${VNC_USER:-$(id -un)}"
PASSWORD="${VNC_PASSWORD:-}"

if [[ -z "$PASSWORD" ]]; then
  echo "ERROR: VNC_PASSWORD environment variable is empty. Set the VNC_PASSWORD GitHub Secret." >&2
  exit 1
fi

if ! [[ "$TARGET_USER" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "ERROR: Invalid macOS username: '${TARGET_USER}'." >&2
  exit 1
fi

if [[ "${#PASSWORD}" -lt 8 ]]; then
  echo "ERROR: VNC_PASSWORD must be at least 8 characters long." >&2
  exit 1
fi

if [[ "${#PASSWORD}" -gt 8 ]]; then
  echo "NOTE: Legacy VNC authentication only reads the first 8 characters of VNC_PASSWORD."
  echo "      Apple Screen Sharing, TigerVNC 1.14+, and bVNC (Apple DH) use your full password."
fi

# 1. Set macOS user password (for Apple DH / Screen Sharing login) and write Apple's
#    legacy VNC XOR-encoded password file without ever printing secrets or hashes.
TARGET_USER="$TARGET_USER" VNC_PASSWORD="$PASSWORD" python3 - <<'PY'
import os
import subprocess

user = os.environ["TARGET_USER"]
password = os.environ["VNC_PASSWORD"]

# Update macOS login password so native Screen Sharing / TigerVNC DH auth works.
subprocess.run(
    ["sudo", "dscl", ".", "-passwd", f"/Users/{user}", password],
    check=True,
)

# Encode legacy VNC password using Apple's fixed 16-byte XOR mask (truncated to 8 bytes).
key = bytes.fromhex("1734516E8BA8C5E2FF1C39567390ADCA")
pw_bytes = password.encode("utf-8")[:8]
encoded = "".join(f"{b ^ (pw_bytes[i] if i < len(pw_bytes) else 0):02X}" for i, b in enumerate(key)) + "\n"

# Write via stdin to avoid putting the encoded string in process arguments or logs.
subprocess.run(
    ["sudo", "tee", "/Library/Preferences/com.apple.VNCSettings.txt"],
    input=encoded.encode("ascii"),
    stdout=subprocess.DEVNULL,
    check=True,
)
subprocess.run(["sudo", "chmod", "600", "/Library/Preferences/com.apple.VNCSettings.txt"], check=True)
subprocess.run(["sudo", "chown", "root:wheel", "/Library/Preferences/com.apple.VNCSettings.txt"], check=True)
PY

# 2. Configure RemoteManagement preferences for Screen Sharing / legacy VNC without
#    enabling ARDAgent (activating ARDAgent via kickstart forces view-only on macOS 10.14+).
sudo defaults write /Library/Preferences/com.apple.RemoteManagement.plist VNCLegacyConnectionsEnabled -bool true
sudo defaults write /Library/Preferences/com.apple.RemoteManagement.plist ScreenSharingReqPermEnabled -bool false

# 3. Grant Screen Capture + PostEvent TCC privileges to com.apple.screensharing.agent
#    when the runner image has SIP disabled (standard on GitHub-hosted macOS runners).
SIP_STATUS="$(csrutil status 2>&1 || true)"
echo "SIP status: ${SIP_STATUS}"

TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"
if [[ -f "$TCC_DB" ]]; then
  sudo python3 - "$TCC_DB" <<'PY' || echo "WARNING: Could not update system TCC.db (SIP may be enabled on this image). Screen Sharing may show a black screen or view-only."
import sqlite3
import sys
import time

db_path = sys.argv[1]
now = int(time.time())
conn = sqlite3.connect(db_path)
try:
    cols = {row[1] for row in conn.execute("PRAGMA table_info(access)").fetchall()}
    desired = [
        ("kTCCServicePostEvent", "com.apple.screensharing.agent"),
        ("kTCCServiceScreenCapture", "com.apple.screensharing.agent"),
    ]
    for service, client in desired:
        conn.execute("DELETE FROM access WHERE service = ? AND client = ?", (service, client))
        row_data = {
            "service": service,
            "client": client,
            "client_type": 0,
            "auth_value": 2,
            "auth_reason": 4,
            "auth_version": 1,
            "indirect_object_identifier_type": 0,
            "indirect_object_identifier": "UNUSED",
            "flags": 0,
            "last_modified": now,
            "last_reminded": now,
        }
        use_cols = [c for c in row_data if c in cols]
        placeholders = ", ".join(["?"] * len(use_cols))
        sql = f"INSERT INTO access ({', '.join(use_cols)}) VALUES ({placeholders})"
        conn.execute(sql, [row_data[c] for c in use_cols])
    conn.commit()
    print("Updated TCC.db entries for com.apple.screensharing.agent.")
finally:
    conn.close()
PY
  sudo killall tccd 2>/dev/null || true
else
  echo "WARNING: System TCC.db not found at ${TCC_DB}."
fi

# 4. Enable and start built-in Screen Sharing daemon (TCP port 5900).
sudo launchctl enable system/com.apple.screensharing 2>/dev/null || true
sudo launchctl load -w /System/Library/LaunchDaemons/com.apple.screensharing.plist 2>/dev/null \
  || sudo launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.screensharing.plist 2>/dev/null \
  || true
sudo launchctl kickstart -k system/com.apple.screensharing 2>/dev/null || true

# 5. Keep the macOS VM awake during the interactive session.
nohup caffeinate -dimsu >/dev/null 2>&1 &
echo $! > /tmp/ntscrt-caffeinate.pid

# 6. Wait briefly and verify port 5900 is listening.
PORT_OK=0
for _ in $(seq 1 10); do
  if netstat -an -p tcp | grep -qE '[.:]5900[[:space:]].*LISTEN'; then
    PORT_OK=1
    break
  fi
  sleep 2
done

if [[ "$PORT_OK" -ne 1 ]]; then
  echo "ERROR: Screen Sharing (TCP port 5900) is not listening." >&2
  netstat -an -p tcp | grep 5900 || true
  exit 1
fi

# 7. Obtain Tailscale IPv4 & MagicDNS name.
TS_BIN="$(command -v tailscale || echo /usr/local/bin/tailscale)"
if [[ ! -x "$TS_BIN" ]]; then
  echo "ERROR: tailscale CLI not found. Ensure tailscale/github-action succeeded." >&2
  exit 1
fi

TS_IP=""
for _ in $(seq 1 12); do
  CANDIDATE="$("$TS_BIN" ip -4 2>/dev/null | head -n 1 || sudo "$TS_BIN" ip -4 2>/dev/null | head -n 1 || true)"
  if [[ "$CANDIDATE" =~ ^100\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    TS_IP="$CANDIDATE"
    break
  fi
  sleep 3
done

if [[ -z "$TS_IP" ]]; then
  echo "ERROR: Could not obtain a Tailscale IPv4 address." >&2
  exit 1
fi

TS_DNS="$("$TS_BIN" status --json 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d.get("Self") or {}).get("DNSName","").rstrip("."))' 2>/dev/null || true)"

# 8. Display & system diagnostics so users know right away if a virtual display exists.
echo "=== macOS ==="
sw_vers
echo "=== Architecture ==="
uname -m
echo "=== Display ==="
DISPLAY_INFO="$(system_profiler SPDisplaysDataType 2>&1 || true)"
echo "$DISPLAY_INFO" | head -n 40
DISPLAY_STATUS="detected"
if ! echo "$DISPLAY_INFO" | grep -qiE "Resolution:|Display Type:"; then
  DISPLAY_STATUS="missing_or_headless"
  echo "WARNING: No active display resolution detected; VNC may show a black screen on this VM host."
fi

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "tailscale_ip=${TS_IP}"
    echo "tailscale_dns=${TS_DNS}"
    echo "vnc_user=${TARGET_USER}"
    echo "display_status=${DISPLAY_STATUS}"
  } >> "$GITHUB_OUTPUT"
fi

echo "Screen Sharing (VNC) enabled on ${TS_IP}:5900 for user '${TARGET_USER}' (display_status=${DISPLAY_STATUS})."
