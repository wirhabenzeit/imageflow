#!/bin/bash
# Builds .build/mac/ImageFlow.app with the CEF editor, or with `--webkit` .build/mac-webkit/ImageFlow.app with the
# WebKit editor. Downloads and verifies the CEF binary distribution into .build/cef on first use.
set -euo pipefail
cd "$(dirname "$0")/.."
# The generated Swift must be what the message schemas say: a stale file compiles, and then drops messages.
if [[ -d node_modules/esbuild ]]; then node scripts/generate-service-protocol.mjs --check
else echo "mac/build.sh: not checked whether the generated Swift is up to date (no node_modules/esbuild; run npm ci)" >&2; fi
canvas=(mac/Sources/Protocol/*.swift mac/Sources/Canvas/*.swift mac/Sources/Sidebar/*.swift mac/Sources/Assets/*.swift mac/Sources/Inspector/*.swift mac/Sources/Photos/*.swift)
app=(mac/Sources/App/*.swift mac/Sources/Navigation/*.swift mac/Sources/Editor/EditorEngine.swift)
plist() {
  # $1 Contents folder, $2 executable, $3 bundle id suffix, $4 extra keys
  cat > "$1/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>ch.wirhabenzeit.imageflow.native$3</string>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleName</key><string>$2</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
<!-- The same description the packaged Electron app carries (scripts/package-mac.mjs): the app process asks
     for read access when Import from Photos… resolves what the picker chose. -->
<key>NSPhotoLibraryUsageDescription</key><string>ImageFlow links photos you pick from Photos and reads them to show and print your books. It never changes your library.</string>
$4
</dict></plist>
PLIST
}

if [[ "${1:-}" == "--webkit" ]]; then
  contents=.build/mac-webkit/ImageFlow.app/Contents
  mkdir -p "$contents/MacOS"
  plist "$contents" ImageFlow '' '<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>'
  swiftc -O -D IMAGEFLOW_WEBKIT -target arm64-apple-macosx14.0 -framework WebKit -framework QuickLookUI "${canvas[@]}" "${app[@]}" mac/Sources/Editor/WebKit/*.swift \
    -o "$contents/MacOS/ImageFlow"
  exit
fi

sdk="$PWD/.build/cef"
archive="$PWD/.build/cef.tar.bz2"
version='156.0.15+gcf671c0+chromium-156.0.8078.80'
hash=a27f1d856e84047657ed2a14caf355fb04480c4fe1963f04249a8a3184af1c30
mkdir -p "$sdk"
if ! grep -qF "$version" "$sdk/include/cef_version.h" 2>/dev/null || [[ ! -f "$sdk/.verified-$version" ]]; then
  if [[ ! -f "$archive" ]] || [[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$hash" ]]; then
    # Download to a private temp file first, so a failed or interrupted curl never leaves a half-written
    # archive behind (the next run would see the file, fail the hash check, and download again anyway).
    partial="$archive.partial.$$"
    if ! curl --proto '=https' --tlsv1.2 --fail --location --retry 2 \
      "https://cef-builds.spotifycdn.com/cef_binary_${version//+/%2B}_macosarm64_minimal.tar.bz2" -o "$partial"; then
      rm -f "$partial"
      exit 1
    fi
    mv "$partial" "$archive"
  fi
  if ! echo "$hash  $archive" | shasum -a 256 -c -; then
    rm -f "$archive"
    exit 1
  fi
  # Extract into a clean SDK folder: leftovers of an older CEF would otherwise stay beside the new files.
  rm -rf "$sdk"
  mkdir -p "$sdk"
  tar -xjf "$archive" --strip-components 1 -C "$sdk"
  touch "$sdk/.verified-$version"
fi
out="$PWD/.build/mac"
contents="$out/ImageFlow.app/Contents"
frameworks="$contents/Frameworks"
name="Chromium Embedded Framework"
mkdir -p "$contents/MacOS" "$frameworks"
if [[ ! -f "$out/.bundled-$version" ]]; then
  # ditto merges into an existing framework; replace it so stale files of an older CEF cannot survive.
  rm -rf "$frameworks/$name.framework"
  ditto "$sdk/Release/$name.framework" "$frameworks/$name.framework"
  touch "$out/.bundled-$version"
fi
plist "$contents" ImageFlow '' ''
flags=(-O2 -mmacosx-version-min=13.0 -std=c++20 -fobjc-arc -I"$sdk")
clang++ "${flags[@]}" mac/Sources/Editor/CEF/Helper.mm -F"$frameworks" -framework "$name" -framework Foundation -o "$out/helper"
install_name_tool -change "@executable_path/../Frameworks/$name.framework/$name" "@executable_path/../../../$name.framework/$name" "$out/helper"
for suffix in '' ' (GPU)' ' (Renderer)' ' (Plugin)' ' (Alerts)'; do
  helper="ImageFlow Helper$suffix"
  sub="$frameworks/$helper.app/Contents"
  mkdir -p "$sub/MacOS"
  cp "$out/helper" "$sub/MacOS/$helper"
  plist "$sub" "$helper" ".helper$(echo "$suffix" | tr -cd 'a-zA-Z')" '<key>LSUIElement</key><true/>'
  codesign -fs - "$sub/MacOS/$helper"
done
clang++ "${flags[@]}" -c mac/Sources/Editor/CEF/Bridge.mm -o "$out/Bridge.o"
swiftc -O -D IMAGEFLOW_CEF -target arm64-apple-macosx13.0 -import-objc-header mac/Sources/Editor/CEF/Bridge.h \
  "${canvas[@]}" "${app[@]}" mac/Sources/Editor/CEF/*.swift "$out/Bridge.o" \
  -F "$frameworks" -framework "$name" -framework QuickLookUI -framework Metal -framework IOSurface -framework QuartzCore -lc++ -o "$contents/MacOS/ImageFlow"
