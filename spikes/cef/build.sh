#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
sdk="$PWD/.build/cef"
archive="$PWD/.build/cef.tar.bz2"
version='156.0.15+gcf671c0+chromium-156.0.8078.80'
hash=a27f1d856e84047657ed2a14caf355fb04480c4fe1963f04249a8a3184af1c30
mkdir -p "$sdk"
if ! grep -qF "$version" "$sdk/include/cef_version.h" 2>/dev/null || [[ ! -f "$sdk/.verified-$version" ]]; then
  if [[ ! -f "$archive" ]] || [[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$hash" ]]; then
    curl --fail --location --retry 2 "https://cef-builds.spotifycdn.com/cef_binary_${version//+/%2B}_macosarm64_minimal.tar.bz2" -o "$archive"
  fi
  echo "$hash  $archive" | shasum -a 256 -c -
  tar -xjf "$archive" --strip-components 1 -C "$sdk"
  touch "$sdk/.verified-$version"
fi
out="$PWD/.build/cef-canvas"
bundle="$out/CanvasCEF.app/Contents"
frameworks="$bundle/Frameworks"
name="Chromium Embedded Framework"
mkdir -p "$bundle/MacOS" "$frameworks"
if [[ ! -f "$out/.bundled-$version" ]]; then
  ditto "$sdk/Release/$name.framework" "$frameworks/$name.framework"
  touch "$out/.bundled-$version"
fi
plist() {
  cat > "$1/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.imageflow.spike.cef$3</string>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleName</key><string>$2</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
$4
</dict></plist>
PLIST
}
plist "$bundle" CanvasCEF '' ''
flags=(-O2 -mmacosx-version-min=13.0 -std=c++20 -fobjc-arc -I"$sdk")
clang++ "${flags[@]}" spikes/cef/Helper.mm -F"$frameworks" -framework "$name" -framework Foundation -o "$out/helper"
install_name_tool -change "@executable_path/../Frameworks/$name.framework/$name" "@executable_path/../../../$name.framework/$name" "$out/helper"
for suffix in '' ' (GPU)' ' (Renderer)' ' (Plugin)' ' (Alerts)'; do
  helper="CanvasCEF Helper$suffix"
  sub="$frameworks/$helper.app/Contents"
  mkdir -p "$sub/MacOS"
  cp "$out/helper" "$sub/MacOS/$helper"
  plist "$sub" "$helper" ".helper$(echo "$suffix" | tr -cd 'a-zA-Z')" '<key>LSUIElement</key><true/>'
  codesign -fs - "$sub/MacOS/$helper"
done
clang++ "${flags[@]}" -c spikes/cef/Bridge.mm -o "$out/Bridge.o"
swiftc -O -target arm64-apple-macosx13.0 -import-objc-header spikes/cef/Bridge.h \
  spikes/native-canvas/Sources/Canvas.swift spikes/cef/main.swift spikes/cef/Sidebar.swift spikes/cef/SidebarHost.swift spikes/cef/Progressive.swift spikes/cef/Benchmark.swift spikes/cef/Gestures.swift "$out/Bridge.o" \
  -F "$frameworks" -framework "$name" -lc++ -o "$bundle/MacOS/CanvasCEF"
