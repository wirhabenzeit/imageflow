#!/bin/sh
# out/Isolation.app for the simulator.
set -e
cd "$(dirname "$0")" && rm -rf out/Isolation.app && mkdir -p out/Isolation.app && cp -R pages out/Isolation.app/
xcrun --sdk iphonesimulator swiftc -swift-version 5 -O -target arm64-apple-ios18.0-simulator -Xlinker -weak-lswiftWebKit main.swift -o out/Isolation.app/Isolation
cat > out/Isolation.app/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Isolation</string><key>CFBundleIdentifier</key><string>ch.wirhabenzeit.imageflow.spike.isolation</string>
<key>CFBundleName</key><string>Isolation</string><key>CFBundlePackageType</key><string>APPL</string><key>MinimumOSVersion</key><string>18.0</string><key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array><key>UILaunchScreen</key><dict/><key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict></dict></plist>
P
codesign -fs - out/Isolation.app
