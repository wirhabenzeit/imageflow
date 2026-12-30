#!/bin/bash
# Installs and starts the built app with the device tool's command: ./run.sh "<agent-device command>"
set -euo pipefail
cd "$(dirname "$0")"
$1 install ch.wirhabenzeit.imageflow.spike.ipad-webkit "$PWD/out/Spike.app" | tail -1
$1 open ch.wirhabenzeit.imageflow.spike.ipad-webkit --relaunch > /dev/null
sleep 1
