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
echo "Media folder ready:   ${MEDIA_DIR}"
echo "Exports folder ready: ${EXPORTS_DIR}"

MEDIA_STATUS="none"
MEDIA_FILE=""
MEDIA_SIZE=""

if [[ -n "${MEDIA_URL// /}" ]]; then
  MEDIA_RESULT="$(python3 - "$MEDIA_URL" "$MEDIA_DIR" <<'PY'
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

url = sys.argv[1].strip()
media_dir = sys.argv[2]

parsed = urllib.parse.urlparse(url)
if parsed.scheme not in ("http", "https"):
    print("failed: Media URL must use http:// or https:// scheme.")
    print("")
    print("")
    raise SystemExit(0)

MIME_EXT = {
    "video/mp4": ".mp4",
    "video/quicktime": ".mov",
    "video/webm": ".webm",
    "video/x-matroska": ".mkv",
    "video/x-msvideo": ".avi",
    "image/png": ".png",
    "image/jpeg": ".jpg",
    "image/gif": ".gif",
    "image/webp": ".webp",
    "image/bmp": ".bmp",
    "image/tiff": ".tif",
}

def sanitize(raw):
    if not raw:
        return ""
    decoded = urllib.parse.unquote(raw)
    name = os.path.basename(decoded.replace("\\", "/"))
    name = re.sub(r"[^A-Za-z0-9._-]", "_", name).strip().strip(".")
    return name

def fmt_size(n):
    if n >= 1024 * 1024:
        return f"{n / (1024 * 1024):.2f} MB"
    if n >= 1024:
        return f"{n / 1024:.1f} KB"
    return f"{n} B"

tmp_path = os.path.join(media_dir, f".tmp-{uuid.uuid4().hex}")
try:
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (compatible; NTSCRT-Hub)"})
    with urllib.request.urlopen(req, timeout=180) as resp:
        ctype = resp.headers.get("Content-Type", "")
        mime = ctype.split(";", 1)[0].strip().lower()
        if mime in ("text/html", "application/xhtml+xml"):
            raise ValueError(f"URL returned an HTML web page ({mime}) instead of a direct image/video file. Use a direct download link.")
        total = 0
        with open(tmp_path, "wb") as f:
            while True:
                chunk = resp.read(1024 * 256)
                if not chunk:
                    break
                f.write(chunk)
                total += len(chunk)
        if total <= 0:
            raise ValueError("Downloaded file is empty (0 bytes).")

        chosen = ""
        cdisp = resp.headers.get("Content-Disposition", "")
        if cdisp:
            m = re.search(r"filename\*\s*=\s*(?:UTF-8|utf-8)''([^;]+)", cdisp)
            if m:
                chosen = sanitize(m.group(1).strip("\"'"))
            else:
                m = re.search(r'filename\s*=\s*"([^"]+)"', cdisp) or re.search(r"filename\s*=\s*([^;\s]+)", cdisp)
                if m:
                    chosen = sanitize(m.group(1).strip("\"'"))
        if not chosen:
            final_url = resp.geturl() or url
            chosen = sanitize(urllib.parse.urlparse(final_url).path)
        if not chosen:
            chosen = sanitize(parsed.path) or "media-file"
        if not os.path.splitext(chosen)[1] and mime in MIME_EXT:
            chosen += MIME_EXT[mime]

    dest = os.path.join(media_dir, chosen)
    os.replace(tmp_path, dest)
    size_txt = fmt_size(total)
    print(f"Downloaded optional media: {dest} ({size_txt}, type: {mime})", file=sys.stderr)
    print("downloaded")
    print(dest)
    print(size_txt)
except Exception as exc:
    if os.path.exists(tmp_path):
        try:
            os.remove(tmp_path)
        except OSError:
            pass
    msg = re.sub(r"[\r\n]+", " ", str(exc)).strip()
    if len(msg) > 200:
        msg = msg[:200] + "..."
    print(f"::warning::Optional media_url download failed: {msg}", file=sys.stderr)
    print(f"failed: {msg}")
    print("")
    print("")
PY
)"
  MEDIA_STATUS="$(printf '%s\n' "$MEDIA_RESULT" | sed -n '1p')"
  MEDIA_FILE="$(printf '%s\n' "$MEDIA_RESULT" | sed -n '2p')"
  MEDIA_SIZE="$(printf '%s\n' "$MEDIA_RESULT" | sed -n '3p')"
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
    echo "media_dir=${MEDIA_DIR}"
    echo "media_status=${MEDIA_STATUS}"
    echo "media_file=${MEDIA_FILE}"
    echo "media_size=${MEDIA_SIZE}"
  } >> "$GITHUB_OUTPUT"
fi

echo "NTSCRT ${TAG_NAME} installed successfully at ${APP_DEST}."
