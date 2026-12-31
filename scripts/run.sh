#!/bin/bash

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

xcodegen generate --spec "$ROOT/project.yml" --project "$ROOT" >/dev/null
xcodebuild build \
    -project "$ROOT/Audio.xcodeproj" \
    -scheme Audio \
    -configuration Debug \
    -destination 'platform=macOS' \
    >/dev/null

BUILD_DIR="$(xcodebuild -project "$ROOT/Audio.xcodeproj" -scheme Audio -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/TARGET_BUILD_DIR =/ {print $2; exit}')"
APP_PATH="$BUILD_DIR/Audio Dev.app"
open "$APP_PATH" "$@"
