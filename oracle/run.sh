#!/bin/bash
# Capture twice on rit10-desktop, verify determinism, and install the first run into oracle/.
# The link to the desktop is slow, so results travel as one compressed tar.
set -euo pipefail
cd "$(dirname "$0")"
HOST=rit10-desktop
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
scp -q harness.js capture.py "$HOST:pepsi/oracle/"
ssh -o BatchMode=yes "$HOST" 'cd C:\Users\ovis1\pepsi\oracle && python capture.py run1 && python capture.py run2 && tar -czf runs.tgz run1 run2'
scp -q "$HOST:pepsi/oracle/runs.tgz" "$tmp/"
tar -xzf "$tmp/runs.tgz" -C "$tmp"
python3 -I verify.py "$tmp/run1" "$tmp/run2"
rm -rf goldens poses logs
mv "$tmp/run1/goldens" "$tmp/run1/poses" "$tmp/run1/logs" .
ssh -o BatchMode=yes "$HOST" 'tasklist /FI "IMAGENAME eq blue pepsi.exe"'
