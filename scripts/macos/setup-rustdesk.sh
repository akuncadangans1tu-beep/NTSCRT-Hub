#!/usr/bin/env bash
set -euo pipefail

PASSWORD="${RUSTDESK_PASSWORD:-}"
if [[ -z "$PASSWORD" ]]; then
  echo "ERROR: RUSTDESK_PASSWORD environment variable is empty. Set the RUSTDESK_PASSWORD GitHub Secret." >&2
  exit 1
fi
if [[ "${#PASSWORD}" -lt 12 ]]; then
  echo "ERROR: RUSTDESK_PASSWORD must be at least 12 characters long (recommended because this repository is public)." >&2
  exit 1
fi

MACHINE_ARCH="$(uname -m)"
case "$MACHINE_ARCH" in
  arm64) RD_ARCH="aarch64" ;;
  x86_64) RD_ARCH="x86_64" ;;
  *)
    echo "ERROR: Unsupported macOS architecture: ${MACHINE_ARCH}" >&2
    exit 1
    ;;
esac

APP_DEST="/Applications/RustDesk.app"
APP_BIN="${APP_DEST}/Contents/MacOS/RustDesk"
PREFS_DIR="$HOME/Library/Preferences/com.carriez.RustDesk"
TMP_DIR="$(cd "$(mktemp -d)" && pwd -P)"
MOUNT_DIR=""

detach_dmg() {
  local target="$1"
  [[ -z "$target" ]] && return 0
  local real_target="$target"
  if [[ -d "$target" ]]; then
    real_target="$(cd "$target" 2>/dev/null && pwd -P || echo "$target")"
  fi
  local mtab
  mtab="$(mount 2>/dev/null || true)"
  if grep -Fq " on ${real_target} " <<<"$mtab" || grep -Fq " on ${target} " <<<"$mtab"; then
    hdiutil detach "$real_target" -quiet || {
      sleep 1
      hdiutil detach "$real_target" -force -quiet || true
    }
  fi
}

cleanup() {
  local exit_code=$?
  detach_dmg "$MOUNT_DIR"
  local mtab
  mtab="$(mount 2>/dev/null || true)"
  if [[ -n "$MOUNT_DIR" ]] && grep -Fq " on ${MOUNT_DIR} " <<<"$mtab"; then
    echo "WARNING: DMG mount point is still busy (${MOUNT_DIR}); skipping temp directory removal." >&2
  else
    rm -rf "$TMP_DIR" 2>/dev/null || true
  fi
  exit "$exit_code"
}
trap cleanup EXIT

RELEASE_INFO="$(python3 - "$RD_ARCH" <<'PY'
import json
import os
import re
import sys
import urllib.error
import urllib.request

arch = sys.argv[1]
api_url = "https://api.github.com/repos/rustdesk/rustdesk/releases/latest"

def fetch_json(url, use_token=True):
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "NTSCRT-Hub",
    }
    token = os.environ.get("GITHUB_TOKEN", "").strip()
    if use_token and token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.loads(resp.read().decode("utf-8"))

try:
    release = fetch_json(api_url, use_token=True)
except urllib.error.HTTPError as exc:
    if exc.code in (401, 403) and os.environ.get("GITHUB_TOKEN"):
        print(f"Token request returned HTTP {exc.code}; retrying unauthenticated...", file=sys.stderr)
        release = fetch_json(api_url, use_token=False)
    else:
        raise

pattern = rf"^rustdesk-.*-{re.escape(arch)}\.dmg$"
assets = release.get("assets", [])
dmg = next((a for a in assets if re.fullmatch(pattern, a.get("name", ""))), None)
if not dmg:
    names = ", ".join(a.get("name", "") for a in assets)
    raise SystemExit(f"No macOS {arch} DMG found in RustDesk release {release.get('tag_name')!r}. Available: {names}")

print(release["tag_name"])
print(dmg["name"])
print(dmg["browser_download_url"])
print(dmg.get("digest") or "")
PY
)"

RD_TAG="$(printf '%s\n' "$RELEASE_INFO" | sed -n '1p')"
ASSET_NAME="$(printf '%s\n' "$RELEASE_INFO" | sed -n '2p')"
ASSET_URL="$(printf '%s\n' "$RELEASE_INFO" | sed -n '3p')"
ASSET_DIGEST="$(printf '%s\n' "$RELEASE_INFO" | sed -n '4p')"

DMG_PATH="${TMP_DIR}/${ASSET_NAME}"
echo "Downloading ${ASSET_NAME} (RustDesk ${RD_TAG})..."
curl -fsSL --retry 3 --max-time 180 -A "NTSCRT-Hub" -o "$DMG_PATH" "$ASSET_URL"

if [[ "$ASSET_DIGEST" == sha256:* ]]; then
  EXPECTED_HASH="$(printf '%s' "${ASSET_DIGEST#sha256:}" | tr '[:upper:]' '[:lower:]')"
  ACTUAL_HASH="$(shasum -a 256 "$DMG_PATH" | awk '{print tolower($1)}')"
  if [[ "$ACTUAL_HASH" != "$EXPECTED_HASH" ]]; then
    echo "ERROR: SHA256 mismatch for ${ASSET_NAME}. Expected ${EXPECTED_HASH}, got ${ACTUAL_HASH}." >&2
    exit 1
  fi
  echo "SHA256 verified: ${ACTUAL_HASH}"
else
  echo "WARNING: No SHA256 digest provided by GitHub API for ${ASSET_NAME}; skipping checksum check."
fi

MOUNT_DIR="${TMP_DIR}/mnt"
mkdir -p "$MOUNT_DIR"
hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MOUNT_DIR" -quiet

if [[ ! -d "${MOUNT_DIR}/RustDesk.app" ]]; then
  echo "ERROR: RustDesk.app not found inside ${ASSET_NAME}." >&2
  exit 1
fi

pkill -x RustDesk 2>/dev/null || true
sudo rm -rf "$APP_DEST"
sudo ditto "${MOUNT_DIR}/RustDesk.app" "$APP_DEST"
sudo xattr -dr com.apple.quarantine "$APP_DEST" 2>/dev/null || true
detach_dmg "$MOUNT_DIR"
MOUNT_DIR=""

if [[ ! -x "$APP_BIN" ]]; then
  echo "ERROR: Executable not found at ${APP_BIN}." >&2
  exit 1
fi

# Detect exact case-sensitive bundle identifier from code signature (matches tccd lookup on macOS 15).
BUNDLE_ID="$(codesign -d -r- "$APP_DEST" 2>&1 | python3 -c 'import re,sys; m=re.search(r"identifier \"([^\"]+)\"", sys.stdin.read()); print(m.group(1) if m else "")' || true)"
if [[ -z "$BUNDLE_ID" ]]; then
  BUNDLE_ID="$(defaults read "${APP_DEST}/Contents/Info.plist" CFBundleIdentifier 2>/dev/null || echo "com.carriez.rustdesk")"
fi
echo "RustDesk bundle ID: ${BUNDLE_ID}"

# Grant macOS TCC permissions when SIP is disabled (standard on GitHub-hosted macOS runners).
SIP_STATUS="$(csrutil status 2>&1 || true)"
echo "SIP status: ${SIP_STATUS}"

TCC_DB="/Library/Application Support/com.apple.TCC/TCC.db"
if [[ -f "$TCC_DB" ]]; then
  sudo python3 - "$TCC_DB" "$BUNDLE_ID" "$APP_BIN" <<'PY' || echo "WARNING: Could not update system TCC.db (SIP may be enabled). RustDesk may show a black screen or require manual permissions."
import sqlite3
import sys
import time

db_path, bundle_id, app_bin = sys.argv[1], sys.argv[2], sys.argv[3]
now = int(time.time())
services = [
    "kTCCServiceScreenCapture",
    "kTCCServiceAccessibility",
    "kTCCServicePostEvent",
    "kTCCServiceListenEvent",
    "kTCCServiceLocalNetwork",
]
clients = [
    (bundle_id, 0),
    (app_bin, 1),
]

conn = sqlite3.connect(db_path)
try:
    cols = {row[1] for row in conn.execute("PRAGMA table_info(access)").fetchall()}
    for service in services:
        for client, client_type in clients:
            conn.execute(
                "DELETE FROM access WHERE service = ? AND client = ? AND client_type = ?",
                (service, client, client_type),
            )
            row_data = {
                "service": service,
                "client": client,
                "client_type": client_type,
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
    print(f"Updated TCC.db entries for {bundle_id} and {app_bin}.")
finally:
    conn.close()
PY
  sudo killall tccd 2>/dev/null || true
else
  echo "WARNING: System TCC.db not found at ${TCC_DB}."
fi

# Pre-create prefs dir as the runner user (never root) so RustDesk can read/update its TOML configs.
mkdir -p "$PREFS_DIR"

# Launch once to generate initial RustDesk config (id, key_pair, salt) in the logged-in Aqua session.
open -a "$APP_DEST"
for _ in $(seq 1 15); do
  if [[ -f "${PREFS_DIR}/RustDesk.toml" ]]; then
    break
  fi
  sleep 1
done

python3 - <<'PY' || true
import subprocess
try:
    subprocess.run(
        ["osascript", "-e", 'tell application "RustDesk" to quit'],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        timeout=10,
    )
except subprocess.TimeoutExpired:
    pass
PY
sleep 2
pkill -x RustDesk 2>/dev/null || true
sleep 1

# On macOS without an installed root LaunchDaemon, `RustDesk --password` silently refuses
# ("Installation and administrative privileges required!" with exit code 0), and running it
# via sudo targets root's per-UID IPC socket instead of the runner's GUI session.
# Write the password directly to RustDesk.toml (RustDesk 1.5.x still accepts plaintext via
# validate_password_plain() when not in hashed "01..." format) and set verification-method
# in RustDesk2.toml's [options] subtable.
echo "Configuring permanent RustDesk password from secret..."
RUSTDESK_PREFS_DIR="$PREFS_DIR" RUSTDESK_PASSWORD="$PASSWORD" python3 - <<'PY'
import os
import re
from pathlib import Path

prefs_dir = Path(os.environ["RUSTDESK_PREFS_DIR"])
password = os.environ["RUSTDESK_PASSWORD"]

def toml_basic_string(value: str) -> str:
    escaped = []
    for ch in value:
        code = ord(ch)
        if ch == "\\":
            escaped.append("\\\\")
        elif ch == '"':
            escaped.append('\\"')
        elif ch == "\b":
            escaped.append("\\b")
        elif ch == "\f":
            escaped.append("\\f")
        elif ch == "\n":
            escaped.append("\\n")
        elif ch == "\r":
            escaped.append("\\r")
        elif ch == "\t":
            escaped.append("\\t")
        elif code < 0x20 or code == 0x7F:
            escaped.append(f"\\u{code:04x}")
        else:
            escaped.append(ch)
    return '"' + "".join(escaped) + '"'

def set_top_level_key(text: str, key: str, raw_value: str) -> str:
    lines = text.splitlines()
    first_table = next((i for i, line in enumerate(lines) if re.match(r"^\s*\[", line)), len(lines))
    key_re = re.compile(rf"^\s*{re.escape(key)}\s*=")
    new_line = f"{key} = {raw_value}"
    for i in range(first_table):
        if key_re.match(lines[i]):
            lines[i] = new_line
            return "\n".join(lines) + "\n"
    lines.insert(first_table, new_line)
    return "\n".join(lines) + "\n"

def set_table_key(text: str, table: str, key: str, raw_value: str) -> str:
    lines = text.splitlines()
    header_re = re.compile(rf"^\s*\[{re.escape(table)}\]\s*$")
    any_header_re = re.compile(r"^\s*\[")
    key_re = re.compile(rf"^\s*{re.escape(key)}\s*=")
    new_line = f"{key} = {raw_value}"

    start = next((i for i, line in enumerate(lines) if header_re.match(line)), None)
    if start is None:
        if lines and lines[-1].strip():
            lines.append("")
        lines.append(f"[{table}]")
        lines.append(new_line)
        return "\n".join(lines) + "\n"

    end = next((i for i in range(start + 1, len(lines)) if any_header_re.match(lines[i])), len(lines))
    for i in range(start + 1, end):
        if key_re.match(lines[i]):
            lines[i] = new_line
            return "\n".join(lines) + "\n"
    lines.insert(start + 1, new_line)
    return "\n".join(lines) + "\n"

prefs_dir.mkdir(parents=True, exist_ok=True)

cfg_path = prefs_dir / "RustDesk.toml"
cfg_text = cfg_path.read_text(encoding="utf-8") if cfg_path.exists() else ""
cfg_updated = set_top_level_key(cfg_text, "password", toml_basic_string(password))
cfg_path.write_text(cfg_updated, encoding="utf-8")
os.chmod(cfg_path, 0o600)

cfg2_path = prefs_dir / "RustDesk2.toml"
cfg2_text = cfg2_path.read_text(encoding="utf-8") if cfg2_path.exists() else ""
cfg2_updated = set_table_key(cfg2_text, "options", "verification-method", "'use-permanent-password'")
cfg2_path.write_text(cfg2_updated, encoding="utf-8")
os.chmod(cfg2_path, 0o600)

try:
    import tomllib
    parsed_cfg = tomllib.loads(cfg_path.read_text(encoding="utf-8"))
    parsed_cfg2 = tomllib.loads(cfg2_path.read_text(encoding="utf-8"))
    assert parsed_cfg.get("password") == password, "RustDesk.toml password mismatch after write"
    assert parsed_cfg2.get("options", {}).get("verification-method") == "use-permanent-password", (
        "RustDesk2.toml verification-method mismatch after write"
    )
except ImportError:
    pass

print("Updated RustDesk.toml and RustDesk2.toml (permanent password set, redacted).")
PY

# Launch RustDesk inside the active GUI session.
open -a "$APP_DEST"

# Prevent macOS idle sleep while session runs.
nohup caffeinate -dimsu >/dev/null 2>&1 &
echo $! > /tmp/ntscrt-caffeinate.pid

echo "Waiting for RustDesk ID registration..."
RD_ID=""
for _ in $(seq 1 20); do
  RAW_ID="$(RUSTDESK_BIN="$APP_BIN" python3 - <<'PY'
import os
import re
import subprocess

try:
    res = subprocess.run(
        [os.environ["RUSTDESK_BIN"], "--get-id"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
        timeout=15,
    )
except (subprocess.TimeoutExpired, OSError):
    raise SystemExit(0)

matches = [
    line.strip()
    for line in (res.stdout or "").splitlines()
    if re.fullmatch(r"[0-9]{5,15}", line.strip())
]
if matches:
    print(matches[-1])
PY
)"
  if [[ -n "$RAW_ID" ]]; then
    RD_ID="$RAW_ID"
    break
  fi
  sleep 3
done

if [[ -z "$RD_ID" ]]; then
  echo "ERROR: Could not retrieve a valid numeric RustDesk ID within timeout." >&2
  exit 1
fi

# Verify permanent password remained persisted after RustDesk started (never print value).
RUSTDESK_PREFS_DIR="$PREFS_DIR" python3 - <<'PY'
import os
import re
from pathlib import Path

cfg_path = Path(os.environ["RUSTDESK_PREFS_DIR"]) / "RustDesk.toml"
text = cfg_path.read_text(encoding="utf-8")
try:
    import tomllib
    pw = str(tomllib.loads(text).get("password", ""))
except ImportError:
    m = re.search(r'(?m)^\s*password\s*=\s*["\']([^"\']*)["\']', text)
    pw = m.group(1) if m else ""
if not pw:
    raise SystemExit("ERROR: RustDesk.toml password is empty after launching RustDesk.")
print("Verified non-empty permanent password persisted in RustDesk.toml (redacted).")
PY

echo "=== macOS ==="
sw_vers
echo "=== Architecture ==="
echo "$MACHINE_ARCH"
echo "=== Display ==="
DISPLAY_INFO="$(system_profiler SPDisplaysDataType 2>&1 || true)"
echo "$DISPLAY_INFO" | head -n 40
DISPLAY_STATUS="detected"
if ! echo "$DISPLAY_INFO" | grep -qiE "Resolution:|Display Type:"; then
  DISPLAY_STATUS="missing_or_headless"
  echo "WARNING: No active display resolution detected on this VM host."
fi

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "rustdesk_id=${RD_ID}"
    echo "rustdesk_version=${RD_TAG}"
    echo "display_status=${DISPLAY_STATUS}"
  } >> "$GITHUB_OUTPUT"
fi

echo "RustDesk ${RD_TAG} ready (ID: ${RD_ID}, display_status=${DISPLAY_STATUS})."
