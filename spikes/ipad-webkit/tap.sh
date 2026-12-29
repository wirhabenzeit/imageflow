#!/bin/bash
# ./tap.sh SHEET X Y : shows a sheet, taps it, and says what the page saw. The device tool is out/ad.
cd "$(dirname "$0")"; node call.mjs show "{\"sheet\":\"$1\"}" > /dev/null; sleep .3; node touch.mjs arm; out/ad press "$2" "$3" > /dev/null; sleep .8; node touch.mjs read "$1"
