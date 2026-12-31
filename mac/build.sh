#!/bin/bash
# Builds .build/mac/ImageFlow.app, or with --release .build/mac-release/ImageFlow.app: the app as users get it, with the ID and the documents of the Electron app and without what
# is only for checks (mac/identity.mjs, CheckMode.swift). It is signed by mac/sign.mjs. Downloads and verifies CEF and Sparkle into .build/cef and .build/sparkle on first use.
# The build is that of mac/ImageFlow.xcodeproj, which Xcode opens too: the same targets, settings and script phases (mac/bundle.sh fills the bundle). This only chooses the
# configuration and puts the app where the checks and the release scripts look for it. The development build is the project's Profile configuration: optimized, as the checks
# measure it, with the ID of a development build. Debug is for Xcode alone.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  '') configuration=Profile; kind=development; out="$PWD/.build/mac"; conditions=() ;;
  --release) configuration=Release; kind=release; out="$PWD/.build/mac-release"; conditions=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) IMAGEFLOW_RELEASE') ;;
  *) echo "Usage: mac/build.sh [--release]" >&2; exit 2 ;;
esac
xcode="$PWD/.build/xcode"
mkdir -p "$xcode" "$out"
# One build of a kind at a time, to the last step: a second one waits, and then finds the bundle whole. The script phases fill it anew each time. The two kinds may be built at the
# same time: each has its own DerivedData, with the pages and the key that go into its bundle, and mac/bundle.sh has locks for what they share.
if [[ -z "${IMAGEFLOW_BUILD_LOCKED:-}" ]]; then
  IMAGEFLOW_BUILD_LOCKED=1 exec /usr/bin/lockf -k "$xcode/build-$kind.lock" bash mac/build.sh "$@"
fi
node mac/update-key.mjs check "$kind"
# Each configuration has a folder of its own: in one, Xcode removes the modules of the other with every change of configuration.
derived="$xcode/$kind" log="$xcode/build-$kind.log"
# SPARKLE_ED_PUBLIC_KEY is a throwaway key of a rehearsal (mac/update-key.mjs). The script phase reads it from a file of this DerivedData and configuration, which no other build
# reads, and only for the time of this build: as a build setting it would compile every module anew whenever it changes.
key="$derived/update-key-$configuration"
mkdir -p "$derived"
trap 'rm -f "$key"' EXIT
if [[ -n "${SPARKLE_ED_PUBLIC_KEY:-}" ]]; then printf %s "$SPARKLE_ED_PUBLIC_KEY" > "$key"; else rm -f "$key"; fi
# IMAGEFLOW_RELEASE: the project sets it for the app's own sources, and this for the package's modules too, whose code for checks (the fake Photos library) a release is
# without; mac/checks/release.mjs looks for it in the program.
# ARCHS: the project's own setting does not reach the package, whose modules would be compiled for Intel too.
if ! xcodebuild -project mac/ImageFlow.xcodeproj -scheme ImageFlow -configuration "$configuration" -derivedDataPath "$derived" -skipPackagePluginValidation -skipMacroValidation \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO ${conditions[@]+"${conditions[@]}"} build > "$log" 2>&1; then
  grep -E '(error|fatal)[: ]|^\*\* BUILD FAILED' "$log" | head -40 >&2 || true
  echo "The build failed: $log" >&2
  exit 1
fi
products="$derived/Build/Products/$configuration"
# Xcode registers what it builds with Launch Services, and macOS would then open books with a build in this folder: a release build has ImageFlow's own ID and documents.
# No setting turns that off, so it is taken back.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$products/ImageFlow.app" > /dev/null 2>&1 || true
# A copy that shares its blocks with Xcode's, which stays whole for the next build. The debug information is beside the app and never in it: mac/release.mjs keeps that of a
# release with it, for crash reports.
# ImageFlow Helper.dSYM is of the one program that all five helper apps have, and ImageFlowThumbnail.appex.dSYM of the extension for the Finder.
rm -rf "$out/ImageFlow.app" "$out/ImageFlow.app.dSYM" "$out/ImageFlow Helper.dSYM" "$out/ImageFlowThumbnail.appex.dSYM"
cp -Rc "$products/ImageFlow.app" "$products/ImageFlow.app.dSYM" "$products/ImageFlow Helper.dSYM" "$products/ImageFlowThumbnail.appex.dSYM" "$out/"
# What points at the files of this build, which the dSYM has (mac/bundle.sh does it for the helpers and the extension). The names of the functions stay (mac/checks/release.mjs).
if [[ "$kind" == release ]]; then strip -S "$out/ImageFlow.app/Contents/MacOS/ImageFlow"; fi
