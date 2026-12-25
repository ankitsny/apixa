#!/bin/bash
# Builds Apixa.app next to this script. Needs Xcode (or Command Line Tools) plus the Metal toolchain.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

# Core Image kernels (Metal). Needs the Metal toolchain: xcodebuild -downloadComponent MetalToolchain
xcrun -sdk macosx metal -fcikernel -c Kernels/ApixaKernels.ci.metal -o .build/ApixaKernels.air
xcrun -sdk macosx metallib -cikernel .build/ApixaKernels.air -o .build/ApixaKernels.metallib
cp .build/ApixaKernels.metallib .build/release/   # for command-line runs of .build/release/Apixa

APP="Apixa.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Apixa "$APP/Contents/MacOS/Apixa"
cp Info.plist "$APP/Contents/Info.plist"
cp .build/ApixaKernels.metallib "$APP/Contents/Resources/"
# App icon: Icon/icon-1024.png (drawn by Icon/make-icon.swift) -> Apixa.icns.
ICONSET=.build/Apixa.iconset
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
    sips -z $s $s Icon/icon-1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) Icon/icon-1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Apixa.icns"
# Signing. Releases are signed with Apixa's self-signed certificate so macOS keeps the app's
# permissions across updates and the updater can check a download came from the same signer.
#   SIGN_P12 + SIGN_P12_PASSWORD  the .p12 certificate (what CI uses); imported into a temporary keychain.
#   SIGN_IDENTITY                 an identity already in your keychain.
#   neither                       ad-hoc signature (local builds).
IDENTITY="${SIGN_IDENTITY:--}"
KEYCHAIN=""
if [ -n "${SIGN_P12:-}" ]; then
    KEYCHAIN="$(mktemp -d)/apixa-signing.keychain-db"
    KEYCHAIN_PASSWORD="$(openssl rand -hex 16)"
    security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
    security set-keychain-settings -lut 900 "$KEYCHAIN"
    security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
    security import "$SIGN_P12" -k "$KEYCHAIN" -P "$SIGN_P12_PASSWORD" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
    # codesign only finds identities in keychains on the search list, so add ours (and restore the list on exit).
    OLD_KEYCHAINS="$(security list-keychains -d user | tr -d '"')"
    # shellcheck disable=SC2086
    security list-keychains -d user -s "$KEYCHAIN" $OLD_KEYCHAINS
    # shellcheck disable=SC2086
    trap 'security list-keychains -d user -s $OLD_KEYCHAINS; security delete-keychain "$KEYCHAIN" 2>/dev/null || true' EXIT
    # A self-signed certificate is not trusted, so find it by hash instead of `find-identity -v`.
    IDENTITY="$(security find-identity -p codesigning "$KEYCHAIN" | awk '/\)/ {print $2; exit}')"
    if [ -z "$IDENTITY" ]; then
        echo "error: no code-signing identity found in $SIGN_P12" >&2
        exit 1
    fi
    echo "Signing with $IDENTITY"
fi
codesign --force --timestamp=none ${KEYCHAIN:+--keychain "$KEYCHAIN"} --sign "$IDENTITY" "$APP" >/dev/null
codesign --verify --strict "$APP"
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /Designated requirement: /p'

echo ""
echo "✅ Built: $(pwd)/$APP"
echo "   Run:   open \"$APP\""
echo "   Install: mv \"$APP\" /Applications/"
