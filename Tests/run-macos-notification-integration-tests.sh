#!/bin/bash
set -euo pipefail

APP_PATH="${COREGUARD_APP_PATH:-$HOME/Applications/CoreGuard/CoreGuard.app}"
APP_EXECUTABLE="$APP_PATH/Contents/MacOS/CoreGuard"

if [[ ! -x "$APP_EXECUTABLE" ]]; then
    echo "CoreGuard is not installed at $APP_PATH; build and install it first." >&2
    exit 1
fi

set +e
"$APP_EXECUTABLE" --notification-smoke-test
status=$?
set -e

if [[ $status -eq 77 ]]; then
    echo "macOS notification integration check skipped: banner authorization is not enabled."
    exit 0
fi
exit "$status"
