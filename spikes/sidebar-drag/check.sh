#!/bin/bash
# check.sh [FOLDER]   Builds the prototype and lets it drag by itself, for at most a minute. Not beside the app's own checks, which open windows too.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release -q 2>&1 | grep -E "error|Sources/SidebarDrag.*warning" || true
mkdir /tmp/imageflow-checks.lock || { echo "Another check of ImageFlow runs."; exit 2; }
trap 'rmdir /tmp/imageflow-checks.lock' EXIT
perl -e 'alarm 60; exec @ARGV' .build/release/SidebarDrag "$@" --check
