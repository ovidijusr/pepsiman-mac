#!/usr/bin/env bash
# Fanless M1 Air build-concurrency guard (max 2 concurrent Swift builds).
# Usage: scripts/build-lock.sh swift test --filter ...
set -euo pipefail
LOCK_DIR="/tmp/pepsiman-mac-build-locks"
mkdir -p "$LOCK_DIR"

SLOT=""
trap 'if [ -n "$SLOT" ]; then rmdir "$SLOT" 2>/dev/null || true; fi' EXIT

while true; do
  for i in 1 2; do
    if mkdir "$LOCK_DIR/slot-$i" 2>/dev/null; then
      SLOT="$LOCK_DIR/slot-$i"
      break 2
    fi
  done
  sleep 1
done

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
"$@"
