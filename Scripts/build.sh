#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALL_DIR="${COREGUARD_INSTALL_DIR:-$HOME/Applications/CoreGuard}"
TARGET_APP="$INSTALL_DIR/CoreGuard.app"
MODE="build"
OUTPUT_APP="${COREGUARD_BUILD_OUTPUT:-$PROJECT_DIR/build/CoreGuard.app}"
OUTPUT_EXPLICIT="false"
SIGNING_IDENTITY="${COREGUARD_CODESIGN_IDENTITY:--}"
TARGET_TRIPLE="arm64-apple-macos14.0"
SIGNING_FLAGS=(--force --sign "$SIGNING_IDENTITY")
if [[ "$SIGNING_IDENTITY" != "-" ]]; then
    SIGNING_FLAGS+=(--options runtime --timestamp)
fi

while (($#)); do
    case "$1" in
        --install)
            MODE="install"
            shift
            ;;
        --output)
            if (($# < 2)); then
                echo "--output requires a destination path." >&2
                exit 2
            fi
            OUTPUT_APP="$2"
            OUTPUT_EXPLICIT="true"
            shift 2
            ;;
        --help)
            echo "Usage: ./Scripts/build.sh [--install] [--output APP_PATH]"
            echo "Default: build to $OUTPUT_APP without installing."
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            echo "Usage: ./Scripts/build.sh [--install] [--output APP_PATH]" >&2
            exit 2
            ;;
    esac
done

if [[ "$MODE" == "install" && "$OUTPUT_EXPLICIT" == "true" ]]; then
    echo "--output is only valid for build-only mode." >&2
    exit 2
fi
if [[ "$MODE" == "build" && "$OUTPUT_APP" == "$TARGET_APP" ]]; then
    echo "Build-only output cannot replace the install target; use --install." >&2
    exit 2
fi

BUILD_DIR="$(/usr/bin/mktemp -d /private/tmp/coreguard-build.XXXXXX)"
STAGED_APP="$BUILD_DIR/CoreGuard.app"
NEXT_APP="$INSTALL_DIR/.CoreGuard.app.new.$$"
BACKUP_APP="$INSTALL_DIR/.CoreGuard.app.previous.$$"
NEXT_OUTPUT="$OUTPUT_APP.new.$$"
BACKUP_OUTPUT="$OUTPUT_APP.previous.$$"

cleanup() {
    if [[ -e "$BACKUP_APP" && ! -e "$TARGET_APP" ]]; then
        /bin/mv "$BACKUP_APP" "$TARGET_APP"
    fi
    if [[ -e "$BACKUP_OUTPUT" && ! -e "$OUTPUT_APP" ]]; then
        /bin/mv "$BACKUP_OUTPUT" "$OUTPUT_APP"
    fi
    /bin/rm -rf "$BUILD_DIR" "$NEXT_APP" "$NEXT_OUTPUT"
}
trap cleanup EXIT

/bin/mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"

if [[ "$MODE" == "install" ]]; then
    /bin/mkdir -p "$INSTALL_DIR"
fi

if [[ "$MODE" == "install" && -e "$TARGET_APP/Contents/MacOS/CoreGuard" ]] && /usr/sbin/lsof -t "$TARGET_APP/Contents/MacOS/CoreGuard" >/dev/null 2>&1; then
    echo "Quit CoreGuard from its menu before rebuilding and installing it." >&2
    exit 1
fi

shopt -s nullglob
SOURCE_FILES=("$PROJECT_DIR"/Sources/*.swift)
if [[ ${#SOURCE_FILES[@]} -eq 0 ]]; then
    echo "No Swift source files found in $PROJECT_DIR/Sources" >&2
    exit 1
fi

/usr/bin/xcrun swiftc \
    -swift-version 6 \
    -parse-as-library \
    -target "$TARGET_TRIPLE" \
    -O \
    -module-cache-path "$BUILD_DIR/ModuleCache" \
    -framework SwiftUI \
    -framework AppKit \
    -framework ServiceManagement \
    -framework UserNotifications \
    -o "$STAGED_APP/Contents/MacOS/CoreGuard" \
    "${SOURCE_FILES[@]}"

/bin/cp "$PROJECT_DIR/Info.plist" "$STAGED_APP/Contents/Info.plist"
/bin/cp "$PROJECT_DIR/PkgInfo" "$STAGED_APP/Contents/PkgInfo"
/bin/cp "$PROJECT_DIR/Resources/"{CoreGuard.icns,bitcoin-128.png,BitcoinCore-COPYING.txt,ASSETS.txt} "$STAGED_APP/Contents/Resources/"
/bin/cp "$PROJECT_DIR/Resources/PrivacyInfo.xcprivacy" "$STAGED_APP/Contents/Resources/"
for localization in "$PROJECT_DIR"/Resources/*.lproj; do
    /usr/bin/ditto "$localization" "$STAGED_APP/Contents/Resources/$(/usr/bin/basename "$localization")"
done
/usr/bin/codesign "${SIGNING_FLAGS[@]}" \
    --entitlements "$PROJECT_DIR/CoreGuard.entitlements" \
    --identifier "dk.coreguard.app" \
    "$STAGED_APP"
/usr/bin/codesign --verify --deep --strict "$STAGED_APP"

if [[ "$MODE" == "build" ]]; then
    /bin/mkdir -p "$(/usr/bin/dirname "$OUTPUT_APP")"
    /usr/bin/ditto "$STAGED_APP" "$NEXT_OUTPUT"
    /usr/bin/codesign --verify --deep --strict "$NEXT_OUTPUT"
    if [[ -e "$OUTPUT_APP" ]]; then
        /bin/mv "$OUTPUT_APP" "$BACKUP_OUTPUT"
    fi
    if ! /bin/mv "$NEXT_OUTPUT" "$OUTPUT_APP"; then
        if [[ -e "$BACKUP_OUTPUT" ]]; then /bin/mv "$BACKUP_OUTPUT" "$OUTPUT_APP"; fi
        echo "Could not publish the built app; the previous output was restored." >&2
        exit 1
    fi
    /bin/rm -rf "$BACKUP_OUTPUT"
    echo "CoreGuard built at: $OUTPUT_APP"
    exit 0
fi

/usr/bin/ditto "$STAGED_APP" "$NEXT_APP"
/usr/bin/codesign --verify --deep --strict "$NEXT_APP"

if [[ -e "$TARGET_APP" ]]; then
    /bin/mv "$TARGET_APP" "$BACKUP_APP"
fi
if ! /bin/mv "$NEXT_APP" "$TARGET_APP"; then
    if [[ -e "$BACKUP_APP" ]]; then /bin/mv "$BACKUP_APP" "$TARGET_APP"; fi
    echo "Could not install the new app; the previous app was restored." >&2
    exit 1
fi
if ! /usr/bin/codesign --verify --deep --strict "$TARGET_APP"; then
    /bin/rm -rf "$TARGET_APP"
    if [[ -e "$BACKUP_APP" ]]; then /bin/mv "$BACKUP_APP" "$TARGET_APP"; fi
    echo "The installed app failed signature verification; the previous app was restored." >&2
    exit 1
fi
/bin/rm -rf "$BACKUP_APP"

echo "CoreGuard built and installed at: $TARGET_APP"
echo "If CoreGuard was already open, quit and reopen it to load the new version."
