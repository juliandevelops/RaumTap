#!/bin/bash
# Builds RaumTap and launches the signed .app from a stable location.
#
# Why not just Cmd+R in Xcode?
# TCC ("Screen & System Audio Recording") identifies apps by code signature
# and bundle path. An app launched from Xcode's DerivedData gets no stable
# entry in System Settings > Privacy & Security, and the permission prompt
# is attributed to Xcode instead of RaumTap. The system prompt is triggered
# by the first AudioDeviceStart on an aggregate device containing a tap,
# not by a Screen Capture preflight call.
#
# Running the built .app from a stable path (default: ~/Applications) makes
# "RaumTap" show up as a toggle in System Settings > Privacy & Security >
# Screen & System Audio Recording, and the dialog appears reliably on Start.
#
# Usage:
#   scripts/run-built-app.sh                          # Debug build -> ~/Applications
#   CONFIGURATION=Release scripts/run-built-app.sh    # Release build
#   DEST_DIR=/Applications scripts/run-built-app.sh   # install elsewhere (may need sudo)
#
# Reset a stale/broken permission entry intentionally (then relaunch):
#   tccutil reset AudioCapture com.juliandevelops.RaumTap
# Older macOS versions may use ScreenCapture instead.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$PROJECT_ROOT/RaumTap/RaumTap.xcodeproj"
SCHEME="RaumTap"
CONFIGURATION="${CONFIGURATION:-Debug}"
DEST_DIR="${DEST_DIR:-$HOME/Applications}"
APP_NAME="RaumTap"

BUILT_PRODUCTS_DIR="$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" -destination 'platform=macOS' \
    -showBuildSettings | awk -F'= ' '/^[[:space:]]*BUILT_PRODUCTS_DIR/ {print $2; exit}')"

echo "==> Building $SCHEME ($CONFIGURATION)..."
xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" -destination 'platform=macOS' build

APP_SRC="$BUILT_PRODUCTS_DIR/$APP_NAME.app"
if [ ! -d "$APP_SRC" ]; then
    echo "ERROR: built app not found at $APP_SRC" >&2
    exit 1
fi

mkdir -p "$DEST_DIR"
APP_DST="$DEST_DIR/$APP_NAME.app"
echo "==> Installing to $APP_DST"
rm -rf "$APP_DST"
# ditto preserves metadata/xattrs (safer for code-signed bundles than cp).
if command -v ditto >/dev/null 2>&1; then
    ditto "$APP_SRC" "$APP_DST"
else
    cp -R "$APP_SRC" "$APP_DST"
fi

# Sanity check: the permission usage description must be in the built Info.plist.
if ! plutil -p "$APP_DST/Contents/Info.plist" | grep -q "NSAudioCaptureUsageDescription"; then
    echo "WARNING: NSAudioCaptureUsageDescription missing from $APP_DST/Contents/Info.plist" >&2
fi

echo "==> Launching $APP_DST"
open "$APP_DST"
echo "==> Done. Press Start in the menu bar; macOS prompts on the first capture start if needed."
