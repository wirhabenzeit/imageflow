#!/bin/bash
# The spike as an app for the iPad simulator: out/Spike.app. After prepare.sh.
set -euo pipefail
cd "$(dirname "$0")"
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)" triple=arm64-apple-ios18.0-simulator
options=(--package-path . --scratch-path .build/ios --product spike --sdk "$sdk" --triple "$triple")
swift build "${options[@]}"
built="$(swift build "${options[@]}" --show-bin-path)"
rm -rf out/Spike.app; mkdir -p out/Spike.app
cp "$built/spike" Info.plist out/Spike.app/
cp -R Resources/{editor,books,templates} out/Spike.app/
for bundle in "$built"/*.bundle; do [[ -d "$bundle" ]] && cp -R "$bundle" out/Spike.app/; done
codesign -fs - out/Spike.app
