#!/usr/bin/env bash
# Auto-updater for Linux TailRemote instances tracking braapais/tailremote releases.
# Run manually or install as a systemd user timer (every 15 min) with `--install-timer`.
set -euo pipefail

MANIFEST_URL="${TAILREMOTE_UPDATE_URL:-https://github.com/braapais/tailremote/releases/latest/download/latest.json}"
ARCH="$(uname -m)"
PLATFORM_KEY="linux-${ARCH}"
LOCAL_STATUS_URL="http://127.0.0.1:17581/api/status"
BIN_DIR="${TAILREMOTE_BIN_DIR:-$HOME/.local/bin}"
WEB_DIR="${TAILREMOTE_WEB_DIR:-$HOME/.local/share/tailremote/web}"
VERSION_FILE="$HOME/.local/share/tailremote/.installed-version"

if [[ "${1:-}" == "--install-timer" ]]; then
    SCRIPT_PATH="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
    UNIT_DIR="$HOME/.config/systemd/user"
    mkdir -p "$UNIT_DIR"
    cat > "$UNIT_DIR/tailremote-autoupdate.service" << EOF
[Unit]
Description=TailRemote Fork Auto-Updater
After=network-online.target

[Service]
Type=oneshot
ExecStart=$SCRIPT_PATH
EOF
    cat > "$UNIT_DIR/tailremote-autoupdate.timer" << EOF
[Unit]
Description=Check TailRemote fork releases every 15 minutes

[Timer]
OnBootSec=1min
OnUnitActiveSec=15min
Persistent=true

[Install]
WantedBy=timers.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now tailremote-autoupdate.timer
    echo "Installed and started tailremote-autoupdate.timer (every 15 min)."
    exit 0
fi

# Skip updating if a remote viewer session is currently active.
if status_json="$(curl -fsS --max-time 3 "$LOCAL_STATUS_URL" 2>/dev/null)"; then
    conns="$(python3 -c 'import sys,json; print(json.load(sys.stdin).get("connections", 0))' <<< "$status_json" 2>/dev/null || echo 0)"
    if [[ "$conns" -gt 0 ]]; then
        echo "TailRemote has $conns active session(s); deferring auto-update."
        exit 0
    fi
fi

manifest="$(curl -fsSL --max-time 15 "$MANIFEST_URL")"
read -r remote_ver download_url expected_sha < <(
    python3 - "$PLATFORM_KEY" <<< "$manifest" << 'PY'
import sys, json
plat = sys.argv[1]
m = json.load(sys.stdin)
asset = m.get("platforms", {}).get(plat)
if not asset:
    sys.exit(0)
ver = asset.get("version") or m.get("version") or ""
urls = asset.get("urls") or ([asset["url"]] if asset.get("url") else [])
sha = asset.get("sha256") or ""
if ver and urls and sha:
    print(ver, urls[0], sha)
PY
)

if [[ -z "${remote_ver:-}" ]]; then
    echo "No release asset available for ${PLATFORM_KEY} in manifest."
    exit 0
fi

local_ver="$(cat "$VERSION_FILE" 2>/dev/null || echo "0.0.0")"
if [[ "$local_ver" == "$remote_ver" ]]; then
    echo "TailRemote Linux is already up to date (v${local_ver})."
    exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "Downloading TailRemote v${remote_ver} for ${PLATFORM_KEY}..."
curl -fsSL --max-time 120 -o "$tmp/release.tar.gz" "$download_url"

actual_sha="$(sha256sum "$tmp/release.tar.gz" | awk '{print $1}')"
if [[ "${actual_sha,,}" != "${expected_sha,,}" ]]; then
    echo "SHA-256 mismatch! Expected $expected_sha, got $actual_sha" >&2
    exit 1
fi

tar -xzf "$tmp/release.tar.gz" -C "$tmp"
mkdir -p "$BIN_DIR" "$(dirname "$VERSION_FILE")"
if [[ -f "$tmp/tailremote" ]]; then
    install -m 755 "$tmp/tailremote" "$BIN_DIR/tailremote"
fi
if [[ -f "$tmp/tailremote-host" ]]; then
    install -m 755 "$tmp/tailremote-host" "$BIN_DIR/tailremote-host"
fi
if [[ -d "$tmp/web" ]]; then
    mkdir -p "$WEB_DIR"
    rsync -a --delete "$tmp/web/" "$WEB_DIR/"
fi
printf '%s\n' "$remote_ver" > "$VERSION_FILE"

if systemctl --user is-active --quiet tailremote-host.service 2>/dev/null; then
    systemctl --user restart tailremote-host.service
    echo "Updated TailRemote to v${remote_ver} and restarted tailremote-host.service."
else
    echo "Updated TailRemote to v${remote_ver}."
fi
