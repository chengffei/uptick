#!/bin/bash
# Installs the latest Uptick release.
#   curl -fsSL https://raw.githubusercontent.com/chengffei/uptick/main/install.sh | bash
#
# Files downloaded with curl carry no quarantine flag, so macOS opens the app without the
# "unidentified developer" prompt. In exchange the script checks what it downloaded:
# the published SHA-256, a valid code signature, and the expected bundle ID and team.
set -euo pipefail

REPO="chengffei/uptick"
BUNDLE_ID="com.chengffei.uptick"
TEAM_ID="TWK29JGBQJ"
DEST="${UPTICK_INSTALL_DIR:-/Applications}"
[ -w "$DEST" ] || DEST="$HOME/Applications"
mkdir -p "$DEST"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Fixed asset names on the latest release; the GitHub API is rate-limited for anonymous use.
BASE="https://github.com/$REPO/releases/latest/download"
ZIP_NAME="Uptick.zip"

echo "==> Downloading the latest Uptick"
curl -fsSL "$BASE/$ZIP_NAME" -o "$WORK/$ZIP_NAME"
curl -fsSL "$BASE/Uptick.sha256" -o "$WORK/sums"
(cd "$WORK" && grep " $ZIP_NAME\$" sums | shasum -a 256 -c - >/dev/null) \
    || { echo "error: checksum does not match" >&2; exit 1; }

ditto -x -k "$WORK/$ZIP_NAME" "$WORK/unzipped"
APP="$WORK/unzipped/Uptick.app"
codesign --verify --deep --strict "$APP" 2>/dev/null || { echo "error: invalid code signature" >&2; exit 1; }
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" = "$BUNDLE_ID" ] \
    || { echo "error: unexpected bundle ID" >&2; exit 1; }
# Read all of codesign's output before matching: piping it into grep -q can kill codesign with
# SIGPIPE, which pipefail then reports as a mismatch.
SIGNER=$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')
[ "$SIGNER" = "$TEAM_ID" ] || { echo "error: unexpected signer (${SIGNER:-none})" >&2; exit 1; }

pkill -x Uptick 2>/dev/null && sleep 1 || true
rm -rf "$DEST/Uptick.app"
ditto "$APP" "$DEST/Uptick.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/Uptick.app/Contents/Info.plist")
echo "==> Installed Uptick $VERSION in $DEST"
[ -n "${UPTICK_NO_OPEN:-}" ] || open "$DEST/Uptick.app"
