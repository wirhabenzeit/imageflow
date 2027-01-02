#!/bin/bash
# Builds .build/mac/ImageFlow.app, or with --release .build/mac-release/ImageFlow.app: the app as users get it, with the ID and the documents of the Electron app and without what
# is only for checks (mac/identity.mjs, AppRun.swift). It is signed by mac/sign.mjs. Downloads and verifies CEF and Sparkle into .build/cef and .build/sparkle on first use.
# The app is what mac/ImageFlow.xcodeproj builds, whole, as in Xcode and in an archive of it (mac/checks/archive.mjs compares them). This only chooses the configuration and puts the app
# where the checks and the release scripts look for it. The development build is the project's Profile configuration: optimized, as the checks
# measure it, with the ID of a development build. Debug is for Xcode alone.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  '') configuration=Profile; kind=development; out="$PWD/.build/mac" ;;
  --release) configuration=Release; kind=release; out="$PWD/.build/mac-release" ;;
  *) echo "Usage: mac/build.sh [--release]" >&2; exit 2 ;;
esac
xcode="$PWD/.build/xcode"
mkdir -p "$xcode" "$out"
# One build of a kind at a time, to the last step: a second one waits, and then finds the bundle whole. The two kinds may be built at the same time: each has its own
# DerivedData, with the pages that go into its bundle, and mac/bundle.sh has locks for what they share.
if [[ -z "${IMAGEFLOW_BUILD_LOCKED:-}" ]]; then
  IMAGEFLOW_BUILD_LOCKED=1 exec /usr/bin/lockf -k "$xcode/build-$kind.lock" bash mac/build.sh "$@"
fi
node mac/update-key.mjs check "$kind"
# Each configuration has a folder of its own: in one, Xcode removes the modules of the other with every change of configuration.
derived="$xcode/$kind" log="$xcode/build-$kind.log"
products="$derived/Build/Products/$configuration" final=()
mkdir -p "$derived"
# A release is put together from nothing, and its programs are linked anew: they were stripped (Release.xcconfig). What they are linked from stays.
if [[ "$kind" == release ]]; then rm -rf "$products"/*.app "$products"/*.appex "$products"/*.dSYM; final=(IMAGEFLOW_FINAL_BUILD=YES); fi
# ARCHS: the project's own setting does not reach the package, whose modules would be compiled for Intel too.
if ! xcodebuild -project mac/ImageFlow.xcodeproj -scheme ImageFlow -configuration "$configuration" -derivedDataPath "$derived" -skipPackagePluginValidation -skipMacroValidation \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO ${final[@]+"${final[@]}"} build > "$log" 2>&1; then
  grep -E '(error|fatal)[: ]|^\*\* BUILD FAILED' "$log" | head -40 >&2 || true
  echo "The build failed: $log" >&2
  exit 1
fi
# A copy that shares its blocks with Xcode's, which stays whole for the next build. The debug information is beside the app and never in it: mac/release.mjs keeps that of a
# release with it, for crash reports. ImageFlow Helper.dSYM is of the one program that all five helper apps are, and ImageFlowThumbnail.appex.dSYM of both
# extensions for the Finder: the files that go from one job of a release to the next are named in its workflow.
rm -rf "$out/ImageFlow.app" "$out/ImageFlow.app.dSYM" "$out/ImageFlow Helper.dSYM" "$out/ImageFlowThumbnail.appex.dSYM"
cp -Rc "$products/ImageFlow.app" "$products/ImageFlow.app.dSYM" "$products/ImageFlowThumbnail.appex.dSYM" "$out/"
cp -c "$products/ImageFlowPreview.appex.dSYM/Contents/Resources/DWARF/ImageFlowPreview" "$out/ImageFlowThumbnail.appex.dSYM/Contents/Resources/DWARF/"
cp -Rc "$products/ImageFlow Helper.app.dSYM" "$out/ImageFlow Helper.dSYM"
# A throwaway key of a rehearsal (mac/update-key.mjs). Into the copy, whose own signature comes later: as a build setting it would compile every module anew whenever it changes.
if [[ -n "${SPARKLE_ED_PUBLIC_KEY:-}" ]]; then plutil -replace SUPublicEDKey -string "$SPARKLE_ED_PUBLIC_KEY" "$out/ImageFlow.app/Contents/Info.plist"; fi
