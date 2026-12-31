#!/bin/bash
# Assert a Release-built app is Developer ID-signed and notarizable.
# Usage: ./scripts/verify-signature.sh <path-to-.app>
set -uo pipefail

APP="${1:?usage: verify-signature.sh <path-to-.app>}"
NAME="$(basename "$APP" .app)"
EXPECTED_TEAM_ID="${EXPECTED_TEAM_ID:-P4RDBS9676}"
EXPECTED_BUNDLE_ID="${EXPECTED_BUNDLE_ID:-com.okbytes.Audio}"
STATUS=0

# Developer ID Application certificate issued by Apple for the expected team and bundle ID.
DEV_ID_REQUIREMENT="anchor apple generic and identifier \"$EXPECTED_BUNDLE_ID\" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"$EXPECTED_TEAM_ID\""

fail() {
    echo "✗ $1" >&2
    STATUS=1
}

INFO="$(codesign -dv --verbose=2 "$APP" 2>&1)"
[[ "$INFO" =~ flags=0x[0-9a-f]+\([^\)]*runtime ]] || fail "$NAME: hardened runtime not enabled"
[[ "$INFO" =~ Timestamp= ]] || fail "$NAME: secure timestamp missing"

codesign --verify --deep --strict -R="$DEV_ID_REQUIREMENT" "$APP" ||
    fail "$NAME.app: Developer ID signature / team ($EXPECTED_TEAM_ID) verification failed"

codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q get-task-allow &&
    fail "$NAME.app: get-task-allow is present (notarization requires it absent)"

if [ "$STATUS" -eq 0 ]; then
    echo "✓ $NAME.app is notarizable"
fi
exit "$STATUS"
