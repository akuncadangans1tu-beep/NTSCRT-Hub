#!/usr/bin/env bash
set -euo pipefail

VERSION="${NTSCRT_VERSION:-latest}"
MEDIA_URL="${MEDIA_URL:-}"
APP_DEST="/Applications/NTSCRT.app"
MEDIA_DIR="$HOME/Desktop/NTSCRT-Media"
EXPORTS_DIR="$HOME/Desktop/NTSCRT-Exports"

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

RELEASE_INFO="$(python3 - "$VERSION" <<'PY'
import json
import os
import re
import sys
import urllib.error
import urllib.request

version = sys.argv[1].strip() or "latest"
if version == "latest":
    api_url = "https://api.github.com/repos/finnmckenty/NTSCRT/releases/latest"
else:
    if not re.fullmatch(r"[A-Za-z0-9._-]+", version):
        raise SystemExit(f"Invalid NTSCRT version tag: {version!r}")
    api_url = f"https://api.github.com/repos/finnmckenty/NTSCRT/releases/tags/{version}"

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

assets = release.get("assets", [])
dmg = next((a for a in assets if re.fullmatch(r"NTSCRT-.*\.dmg", a.get("name", ""))), None)
if not dmg:
    names = ", ".join(a.get("name", "") for a in assets)
    raise SystemExit(f"No macOS DMG asset found in release {release.get('tag_name')!r}. Available: {names}")

digest = dmg.get("digest") or ""
print(release["tag_name"])
print(dmg["name"])
print(dmg["browser_download_url"])
print(digest)
PY
)"

TAG_NAME="$(printf '%s\n' "$RELEASE_INFO" | sed -n '1p')"
ASSET_NAME="$(printf '%s\n' "$RELEASE_INFO" | sed -n '2p')"
ASSET_URL="$(printf '%s\n' "$RELEASE_INFO" | sed -n '3p')"
ASSET_DIGEST="$(printf '%s\n' "$RELEASE_INFO" | sed -n '4p')"

DMG_PATH="${TMP_DIR}/${ASSET_NAME}"
echo "Downloading ${ASSET_NAME} (release ${TAG_NAME})..."
curl -fsSL --retry 3 -A "NTSCRT-Hub" -o "$DMG_PATH" "$ASSET_URL"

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

if [[ ! -d "${MOUNT_DIR}/NTSCRT.app" ]]; then
  echo "ERROR: NTSCRT.app not found inside ${ASSET_NAME}." >&2
  exit 1
fi

sudo rm -rf "$APP_DEST"
sudo ditto "${MOUNT_DIR}/NTSCRT.app" "$APP_DEST"
sudo xattr -dr com.apple.quarantine "$APP_DEST" 2>/dev/null || true
detach_dmg "$MOUNT_DIR"
MOUNT_DIR=""

APP_BIN="${APP_DEST}/Contents/MacOS/NTSCRT"
if [[ ! -x "$APP_BIN" ]]; then
  echo "ERROR: Executable not found at ${APP_BIN}." >&2
  exit 1
fi

echo "Installed architectures: $(lipo -archs "$APP_BIN" 2>/dev/null || file "$APP_BIN")"
"$APP_BIN" help | sed -n '1,3p'

mkdir -p "$MEDIA_DIR" "$EXPORTS_DIR"

if [[ -n "${MEDIA_URL// /}" ]]; then
  SAFE_NAME="$(python3 - "$MEDIA_URL" <<'PY'
import os
import re
import sys
import urllib.parse

url = sys.argv[1].strip()
parsed = urllib.parse.urlparse(url)
if parsed.scheme not in ("http", "https"):
    raise SystemExit("Media URL must use http:// or https:// scheme.")
name = os.path.basename(parsed.path) or "media-file"
name = re.sub(r"[^A-Za-z0-9._-]", "_", name)
print(name)
PY
)"
  echo "Downloading optional media to ${MEDIA_DIR}/${SAFE_NAME}..."
  curl -fsSL --retry 3 -o "${MEDIA_DIR}/${SAFE_NAME}" "$MEDIA_URL"
fi

cat > "$HOME/Desktop/Open NTSCRT.command" <<'EOF'
#!/usr/bin/env bash
open -a "/Applications/NTSCRT.app"
EOF
chmod +x "$HOME/Desktop/Open NTSCRT.command"

cat > "$HOME/Desktop/Stop Session.command" <<'EOF'
#!/usr/bin/env bash
echo "This will end the current GitHub Actions session and destroy this temporary runner."
read -r -p "Stop this session now? [y/N] " reply
if [[ "$reply" =~ ^[Yy]$ ]]; then
  touch /tmp/ntscrt-stop-session
  echo "Stop signal sent. The runner will shut down within ~15 seconds."
fi
EOF
chmod +x "$HOME/Desktop/Stop Session.command"

cat > "$HOME/Desktop/SESSION-INFO.txt" <<EOF
NTSCRT Temporary GitHub-Hosted macOS Session
============================================
- Double-click "Open NTSCRT.command" on the Desktop (or open NTSCRT from /Applications).
- Put input files in:   ${MEDIA_DIR}
- Save exports to:      ${EXPORTS_DIR}
  (Exports are ONLY uploaded as a workflow artifact if upload_exports=true.)
- CLI path:             /Applications/NTSCRT.app/Contents/MacOS/NTSCRT
- Double-click "Stop Session.command" when finished to end the job cleanly.
- All files on this VM are permanently deleted when the job stops.
EOF

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "tag=${TAG_NAME}"
    echo "asset=${ASSET_NAME}"
    echo "exports_dir=${EXPORTS_DIR}"
  } >> "$GITHUB_OUTPUT"
fi

echo "NTSCRT ${TAG_NAME} installed successfully at ${APP_DEST}."
