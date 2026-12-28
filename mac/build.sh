#!/bin/bash
# Builds .build/mac/ImageFlow.app, or with --release .build/mac-release/ImageFlow.app: the app as users get it, with the ID and the documents of the Electron app and without what
# is only for checks (mac/identity.mjs, CheckMode.swift). It is signed by mac/sign.mjs. Downloads and verifies CEF and Sparkle into .build/cef and .build/sparkle on first use.
# The build is that of mac/ImageFlow.xcodeproj, which Xcode opens too: the same targets, settings and script phases (mac/bundle.sh fills the bundle). This only chooses the
# configuration and puts the app where the checks and the release scripts look for it. The development build is the project's Profile configuration: optimized, as the checks
# measure it, with the ID of a development build. Debug is for Xcode alone.
set -euo pipefail
cd "$(dirname "$0")/.."
derived="$PWD/.build/xcode"
case "${1:-}" in
  --locked) ;;
  '') configuration=Profile; kind=development; out="$PWD/.build/mac" ;;
  --release) configuration=Release; kind=release; out="$PWD/.build/mac-release" ;;
  *) echo "Usage: mac/build.sh [--release]" >&2; exit 2 ;;
esac
[[ "${1:-}" == --locked ]] || node mac/update-key.mjs check "$kind"
if [[ "${1:-}" != --locked ]]; then mkdir -p "$derived" "$out"; log="$derived/build-$kind.log"; fi
# One build at a time in a folder of Xcode's: a second waits. SPARKLE_ED_PUBLIC_KEY is a throwaway key of a rehearsal (mac/update-key.mjs). The script phases read it from a
# file, and only for the time of this build: as a build setting it would compile every module anew whenever it changes.
build() {
  trap 'rm -f "$derived/update-key"' EXIT
  if [[ -n "${SPARKLE_ED_PUBLIC_KEY:-}" ]]; then printf %s "$SPARKLE_ED_PUBLIC_KEY" > "$derived/update-key"; else rm -f "$derived/update-key"; fi
  xcodebuild -project mac/ImageFlow.xcodeproj -scheme ImageFlow -configuration "$configuration" -derivedDataPath "$derived" -skipPackagePluginValidation -skipMacroValidation build
}
if [[ "${1:-}" == --locked ]]; then configuration=$2; build; exit; fi
if ! /usr/bin/lockf -k "$derived/build.lock" bash "$0" --locked "$configuration" > "$log" 2>&1; then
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
rm -rf "$out/ImageFlow.app" "$out/ImageFlow.app.dSYM"
cp -Rc "$products/ImageFlow.app" "$products/ImageFlow.app.dSYM" "$out/"
# What points at the files of this build, which the dSYM has. The names of the functions stay (mac/checks/release.mjs).
if [[ "$kind" == release ]]; then strip -S "$out/ImageFlow.app/Contents/MacOS/ImageFlow"; fi
