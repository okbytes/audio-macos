#!/bin/bash

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
    printf '%s\n' \
        'Usage: scripts/check.sh [--format-only] [--lint-only]' \
        'Default: strict formatting lint, architecture lints, warning-free macOS build, and unit tests.' \
        'Fix formatting with: xcrun swift-format format --in-place --configuration .swift-format --recursive Audio AudioTests'
}

FORMAT_ONLY=0
LINT_ONLY=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --format-only) FORMAT_ONLY=1; shift ;;
        --lint-only) LINT_ONLY=1; shift ;;
        *) usage >&2; exit 1 ;;
    esac
done

LOG_DIR="$ROOT/build/logs/$(date +%Y%m%d-%H%M%S)-check"
mkdir -p "$LOG_DIR"

echo "==> Format check"
xcrun swift-format lint --strict --configuration .swift-format --recursive Audio AudioTests

if [ "$FORMAT_ONLY" -eq 1 ]; then
    exit 0
fi

echo "==> Architecture lint"
/usr/bin/python3 "$ROOT/scripts/lint-rules.py"

if [ "$LINT_ONLY" -eq 1 ]; then
    exit 0
fi

echo "==> Generate Xcode project"
xcodegen generate --spec "$ROOT/project.yml" --project "$ROOT" > "$LOG_DIR/generate.log" 2>&1

echo "==> Build & test (macOS)"
TEST_LOG="$LOG_DIR/test.log"
set +e
xcodebuild test \
    -project "$ROOT/Audio.xcodeproj" \
    -scheme Audio \
    -destination 'platform=macOS' \
    > "$TEST_LOG" 2>&1
XCODE_STATUS=$?
set -e

grep -E '(Test Suite|Test Case|Test run|Executed|Passed|Failed|error:|warning:|\*\* TEST)' "$TEST_LOG" || true

if [ "$XCODE_STATUS" -ne 0 ]; then
    echo "xcodebuild test failed (exit $XCODE_STATUS). Full log: $TEST_LOG" >&2
    exit "$XCODE_STATUS"
fi

# Xcode emits an AppIntents metadata note for apps without AppIntents.framework.
if grep -E '(^|[[:space:]])warning: ' "$TEST_LOG" | grep -v 'Metadata extraction skipped, no AppIntents.framework dependency found' | sort -u | grep .; then
    echo "The build has warnings. Full log: $TEST_LOG" >&2
    exit 1
fi

echo "All checks passed."
