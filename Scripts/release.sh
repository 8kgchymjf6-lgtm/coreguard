#!/bin/bash
set -euo pipefail

if (($# < 2 || $# > 3)); then
    echo "Usage: ./Scripts/release.sh APP_PATH KEYCHAIN_PROFILE [OUTPUT_ZIP]" >&2
    exit 2
fi

APP_PATH="$1"
KEYCHAIN_PROFILE="$2"
OUTPUT_ZIP="${3:-${APP_PATH%/}.zip}"
TEMP_ZIP="${OUTPUT_ZIP}.notarization-upload.zip"
trap '/bin/rm -f "$TEMP_ZIP"' EXIT

if [[ ! -d "$APP_PATH" || ! -d "$APP_PATH/Contents" ]]; then
    echo "APP_PATH must point to a macOS .app bundle." >&2
    exit 2
fi

/usr/bin/codesign --verify --deep --strict "$APP_PATH"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$TEMP_ZIP"
/usr/bin/xcrun notarytool submit "$TEMP_ZIP" --keychain-profile "$KEYCHAIN_PROFILE" --wait
/usr/bin/xcrun stapler staple "$APP_PATH"
/usr/bin/xcrun stapler validate "$APP_PATH"
/usr/sbin/spctl --assess --type execute --verbose "$APP_PATH"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$OUTPUT_ZIP"
/bin/rm -f "$TEMP_ZIP"
trap - EXIT
echo "Notarized release archive created at: $OUTPUT_ZIP"
