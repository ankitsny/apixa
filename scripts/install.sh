#!/bin/sh
# Installs or updates Apixa from the latest GitHub release.
#   curl -fsSL https://raw.githubusercontent.com/ankitsny/apixa/main/scripts/install.sh | sh
# Every release is signed with the same certificate, so updating keeps the permissions you already granted.
set -eu

REPO="ankitsny/apixa"
DEST="/Applications"
[ -w "$DEST" ] || DEST="$HOME/Applications"
mkdir -p "$DEST"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Release zips are versioned (Apixa-1.0.3.zip), so find the asset through the API.
URL="$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
    | grep -o '"browser_download_url": *"[^"]*Apixa-[^"]*\.zip"' | head -1 | sed 's/.*"\(https[^"]*\)"/\1/')"
[ -n "$URL" ] || { echo "Couldn't find the latest Apixa release." >&2; exit 1; }

echo "Downloading $(basename "$URL")…"
curl -fsSL -o "$TMP/Apixa.zip" "$URL"
if curl -fsSL -o "$TMP/Apixa.zip.sha256" "$URL.sha256" 2>/dev/null; then
    expected="$(cut -d' ' -f1 < "$TMP/Apixa.zip.sha256")"
    actual="$(shasum -a 256 "$TMP/Apixa.zip" | cut -d' ' -f1)"
    [ "$expected" = "$actual" ] || { echo "Checksum mismatch; not installing." >&2; exit 1; }
fi
ditto -x -k "$TMP/Apixa.zip" "$TMP"
codesign -dvv "$TMP/Apixa.app" 2>&1 | grep -q "Authority=Apixa Self-Signed Code Signing" \
    || { echo "The download isn't signed by Apixa's certificate; not installing." >&2; exit 1; }

if pgrep -xq Apixa; then
    osascript -e 'tell application id "com.bismita.apixa" to quit' >/dev/null 2>&1 || true
    sleep 2
    pkill -x Apixa || true
fi

# An older copy goes to the Trash (recoverable), never deleted.
if [ -e "$DEST/Apixa.app" ]; then
    mv "$DEST/Apixa.app" "$HOME/.Trash/Apixa $(date +%Y-%m-%d-%H%M%S).app"
fi
mv "$TMP/Apixa.app" "$DEST/Apixa.app"
echo "Installed $DEST/Apixa.app"
open "$DEST/Apixa.app"
