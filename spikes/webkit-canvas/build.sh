#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
contents=.build/webkit-canvas/CanvasWebKit.app/Contents
mkdir -p "$contents/MacOS"
cat > "$contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CanvasWebKit</string>
<key>CFBundleIdentifier</key><string>dev.imageflow.canvas-webkit</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
swiftc -O -D WEBKIT -target arm64-apple-macosx14.0 -framework WebKit \
  spikes/native-canvas/Sources/Canvas.swift spikes/cef/main.swift spikes/cef/Progressive.swift \
  spikes/webkit-canvas/{Browser,Probe,Snapshot}.swift -o "$contents/MacOS/CanvasWebKit"
