#!/bin/bash
# out/Bench.app, from CEF as mac/build.sh has built it into another app: ./build.sh PATH/TO/.build   (its cef/ and mac/ImageFlow.app are only read)
set -euo pipefail
cd "$(dirname "$0")"
built=$1; root=../../..
mkdir -p Vendor out
[ -d Vendor/cef ] || cp -Rc "$built/cef" Vendor/cef
mkdir -p Vendor/mac Vendor/CEFBridge/include Sources/shared
# By content, so that what did not change is not compiled again.
rsync -rc --delete --exclude BookPageServer.swift --exclude DeclarationsPage.swift $root/mac/Sources Vendor/mac/
cp $root/mac/Package.swift Vendor/mac/
cp $root/mac/Sources/BookPages/BookPageServer.swift Vendor/mac/Sources/BookPages/
cp $root/mac/Sources/BookTemplate/DeclarationsPage.swift Vendor/mac/Sources/BookTemplate/
# The tests are not copied.
sed -i '' -E '/\.testTarget\(/d' Vendor/mac/Package.swift
# On a Mac the pages are at https, which WebKit lets no app answer. The only two lines that differ from the app's.
sed -i '' 's/public static let current = https/public static let current = CommandLine.arguments.contains("webkit") ? app : https/' Vendor/mac/Sources/BookPages/BookPageServer.swift
sed -i '' 's/defaultOrigin = "https:\/\/render"/defaultOrigin = CommandLine.arguments.contains("webkit") ? "imageflow-render:\/\/render" : "https:\/\/render"/' Vendor/mac/Sources/BookTemplate/DeclarationsPage.swift
for file in BookPages/BookPageServer BookTemplate/DeclarationsPage; do grep -q 'contains("webkit")' Vendor/mac/Sources/$file.swift; done
rsync -c $root/mac/Sources/Editor/CEF/*.h $root/mac/Sources/Editor/CEF/*.inc $root/mac/Sources/Editor/CEF/Bridge.mm Vendor/CEFBridge/
rsync -c $root/mac/Sources/Editor/EditorEngine.swift $root/mac/Sources/Editor/CEF/{CEFEngine,CEFHiddenPages,CEFPreviewRenderer}.swift ../Sources/{WebKitEngine,SpikeBook}.swift Sources/shared/
swift build -c release --product bench 2>&1 | grep -E "error: |omplete!" | grep -v warning | cut -c1-260 | head -30
app=out/Bench.app/Contents
rm -rf out/Bench.app; mkdir -p $app/{MacOS,Resources,Frameworks}
# Chromium looks for helpers of the name of the program.
cp "$(swift build -c release --show-bin-path)/bench" $app/MacOS/ImageFlow
install_name_tool -add_rpath @executable_path/../Frameworks $app/MacOS/ImageFlow 2>/dev/null || true
cp -Rc "$built/mac/ImageFlow.app/Contents/Frameworks/Chromium Embedded Framework.framework" "$built/mac/ImageFlow.app/Contents/Frameworks/"ImageFlow\ Helper*.app $app/Frameworks/
cp -R "$(swift build -c release --show-bin-path)"/*.bundle $app/Resources/ 2>/dev/null || true
cp -Rc ../Resources/{books,editor,templates} $app/Resources/
cat > $app/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>ImageFlow</string><key>CFBundleIdentifier</key><string>ch.wirhabenzeit.imageflow.spike.engines</string>
<key>CFBundleName</key><string>Bench</string><key>CFBundlePackageType</key><string>APPL</string><key>LSMinimumSystemVersion</key><string>15.0</string><key>NSHighResolutionCapable</key><true/><key>LSUIElement</key><true/></dict></plist>
P
codesign -fs - out/Bench.app
