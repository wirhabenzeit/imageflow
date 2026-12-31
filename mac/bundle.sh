#!/bin/bash
# What the app's bundle has beside its program. The script phases of mac/ImageFlow.xcodeproj run this, in Xcode and in mac/build.sh, which builds that project:
#   bundle.sh sdk                      what the program is compiled with: CEF and Sparkle, downloaded and verified into .build/cef and .build/sparkle on first use
#   bundle.sh bundle CONTENTS SCRATCH HELPER
#                                      everything else, into the Contents folder of an app; HELPER is the program of the target ImageFlowCEFHelper
# IMAGEFLOW_CONFIGURATION is release for the app that users get, and development, or not set, for any other (mac/identity.mjs).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
sdk="$PWD/.build/cef"
version='158.0.7+g8900448+chromium-158.0.8127.108'
cef_name="Chromium Embedded Framework"
sparkle="$PWD/.build/sparkle"
sparkle_version=2.11.1

# Something is not installed or built: a development build goes without it, a release build fails.
lacks() {
  echo "$1" >&2
  if [[ "${IMAGEFLOW_CONFIGURATION:-development}" == release ]]; then exit 1; fi
}
generated() {
  node scripts/generate-version.mjs --check
  # The generated Swift must be what the message schemas say: a stale file compiles, and then drops messages.
  if [[ -d node_modules/esbuild ]]; then node scripts/generate-page-protocol.mjs --check; node scripts/generate-mcp-contract.mjs --check
  else echo "mac/bundle.sh: not checked whether the generated Swift is up to date (no node_modules/esbuild; run npm ci)" >&2; fi
}
# All that the pages load (mac/web/build.mjs), into the scratch folder, which is of this target and configuration alone: a build that runs at the same time, or `npm run build`, has its own.
# Of `bundle` and not of `sdk`: only the app's own target has IMAGEFLOW_CONFIGURATION, and a release has no handle for checks in the page.
web_pages() {
  # $1 scratch folder
  local options=()
  if [[ "${IMAGEFLOW_CONFIGURATION:-development}" == release ]]; then options=(--release); fi
  if [[ ! -d node_modules/esbuild || ! -d node_modules/vite ]]; then rm -rf "$1/editor"; lacks "mac/bundle.sh: the pages of the app are not built (no node_modules; run npm ci)"; return; fi
  node mac/web/build.mjs --out "$1/editor" ${options[@]+"${options[@]}"}
}
# The program that compiles templates (mac/Sources/TemplateCompiler), as npm ci installed it: the binary the Electron app ships too.
# The Swift side speaks the protocol of one version of it, so another one is not put into the app.
template_compiler() {
  # $1 Contents folder
  local binary=node_modules/@esbuild/darwin-arm64/bin/esbuild wanted found
  # A new file, not new bytes in the old one: macOS ends a program whose file was written over.
  rm -f "$1/Helpers/esbuild"
  if [[ ! -x "$binary" ]]; then lacks "mac/bundle.sh: the app has no template compiler (no $binary; run npm ci)"; return; fi
  wanted="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' mac/Sources/TemplateCompiler/EsbuildTemplateCompiler.swift)"
  found="$("$binary" --version)"
  if [[ "$found" != "$wanted" ]]; then echo "mac/bundle.sh: node_modules has esbuild $found, and mac/Sources/TemplateCompiler is written for $wanted" >&2; exit 1; fi
  mkdir -p "$1/Helpers"
  cp "$binary" "$1/Helpers/esbuild"
}
# The program that checks the types of templates (NativeTypeChecker.swift), Microsoft's own build from npm, whose checksum package-lock.json has, and the declarations
# it checks against: TypeScript's libraries, the React the app gives templates and the `imageflow` of this checkout.
type_checker() {
  # $1 Contents folder
  local package=node_modules/@typescript/typescript-darwin-arm64 types="$1/Resources/template-types" wanted found folder
  rm -rf "$1/Helpers/tsc" "$1/Helpers/lib.d.ts" "$types"
  if [[ ! -x "$package/lib/tsc" ]]; then lacks "mac/bundle.sh: the app has no template type checker (no $package; run npm ci)"; return; fi
  wanted="Version $(sed -n 's/.*static let version = "\(.*\)".*/\1/p' mac/Sources/TemplateCompiler/NativeTypeChecker.swift)"
  found="$("$package/lib/tsc" --version)"
  if [[ "$found" != "$wanted" ]]; then echo "mac/bundle.sh: node_modules has TypeScript $found, and mac/Sources/TemplateCompiler is written for $wanted" >&2; exit 1; fi
  mkdir -p "$1/Helpers" "$types"/{imageflow,react,csstype,lib}
  cp "$package/lib/tsc" "$1/Helpers/tsc"
  cp "$package"/{LICENSE,NOTICE.txt} "$package"/lib/*.d.ts "$types/lib"
  # It does not start without this file beside it, which it does not read. A link, since a file that is no program cannot be signed there.
  ln -sf ../Resources/template-types/lib/lib.d.ts "$1/Helpers/lib.d.ts"
  cp authoring/*.d.ts "$types/imageflow"
  # Whole: they are written into books too, byte for byte as the Electron app writes them (mac/Sources/TemplateCompiler/AuthoringSDK.swift).
  for folder in @types/react csstype; do cp -R "node_modules/$folder/" "$types/${folder##*/}"; done
}
# The render frames and the presentation (src/main.tsx), in which the app runs templates (mac/Sources/OpenBook/TemplatePages.swift), the page of the sheet that is edited, and what connects
# the presentation to the app (mac/Sources/BookPages/EditorPage.swift). Exactly what `web_pages` made, in a copy, so that the app has it wherever it is.
editor_app() {
  # $1 Contents folder, $2 scratch folder
  rm -rf "$1/Resources/editor"
  if [[ ! -f "$2/editor/index.html" ]]; then lacks "mac/bundle.sh: the app has no editor"; return; fi
  cp -R "$2/editor" "$1/Resources/editor"
}
# The hashes of the templates ImageFlow ships or has shipped: they may reach the sites they declare (mac/Sources/OpenBook/BookSites.swift).
own_templates() {
  # $1 Contents folder
  mkdir -p "$1/Resources"
  node --input-type=module -e 'import { readFile } from "node:fs/promises"; import { builtInHashes, releasedFile } from "./scripts/released-templates.mjs";
    const released = Object.keys(JSON.parse(await readFile(releasedFile, "utf8")).templates), current = (await builtInHashes()).map(({ hash }) => hash);
    console.log(JSON.stringify([...new Set([...released, ...current])].sort()));' > "$1/Resources/own-templates.json"
}
# The templates that New Book offers (mac/Sources/App/AppTemplates.swift), without what belongs to this checkout. A new book gets the declarations of `type_checker` beside them.
starters() {
  # $1 Contents folder
  local folder
  # `authoring-sdk`: an earlier build had it.
  rm -rf "$1/Resources/starters" "$1/Resources/authoring-sdk"
  mkdir -p "$1/Resources/starters"
  cp sample/starters.json "$1/Resources/starters/"
  for folder in $(sed -n 's/.*"folder": "\([a-z-]*\)".*/\1/p' sample/starters.json); do
    mkdir -p "$1/Resources/starters/$folder"
    rsync -a --exclude '.*' --exclude node_modules "sample/$folder/template" "$1/Resources/starters/$folder/"
  done
}
# The plugin for Lightroom Classic, which the app installs on request (mac/Sources/Pictures/LightroomApp.swift).
lightroom_plugin() {
  # $1 Contents folder
  mkdir -p "$1/Resources"
  rm -rf "$1/Resources/ImageFlow.lrplugin"
  cp -R resources/ImageFlow.lrplugin "$1/Resources/"
}
# The program agents start (mac/AgentHelper), what it and the app offer them, and the skills it serves.
agent_helper() {
  # $1 Contents folder
  local package=mac/AgentHelper built=.build/mac-agent-helper name names
  # Exactly the versions in its Package.resolved. The first build fetches them.
  swift build -c release --package-path "$package" --scratch-path "$built" --product imageflow-mcp --force-resolved-versions
  mkdir -p "$1/Helpers" "$1/Resources"
  # A new file, as for esbuild.
  rm -rf "$1/Helpers/imageflow-mcp" "$1/Resources"/{agents,skills,licenses}
  strip -x -o "$1/Helpers/imageflow-mcp" "$built/release/imageflow-mcp"
  codesign -fs - "$1/Helpers/imageflow-mcp"
  cp -R mac/Sources/Agents/Resources "$1/Resources/agents"
  # Of the extension for Claude Desktop (mac/Sources/AgentTools/AgentApps.swift).
  cp resources/extension-icon.png "$1/Resources/agents/"
  cp -R skills "$1/Resources/skills"
  # Of every package that it is resolved with. SwiftPM names a checkout by the end of its address; the folder of checkouts itself may still have packages of an earlier version.
  names="$(sed -n 's/.*"location" : ".*\/\([^/"]*\)".*/\1/p' "$package/Package.resolved" | sed 's/\.git$//')"
  if [[ -z "$names" ]]; then echo "mac/bundle.sh: no packages found in $package/Package.resolved" >&2; exit 1; fi
  for name in $names; do
    mkdir -p "$1/Resources/licenses/$name"
    find "$built/checkouts/$name" -maxdepth 1 \( -iname 'license*' -o -iname 'licence*' -o -iname 'copying*' -o -iname 'notice*' \) -exec cp {} "$1/Resources/licenses/$name" \;
    if [[ -z "$(ls "$1/Resources/licenses/$name")" ]]; then echo "mac/bundle.sh: the package $name has no licence" >&2; exit 1; fi
  done
  # Built into Yams, which does not have its licence.
  cp -R "$package/licenses/libyaml" "$1/Resources/licenses/libyaml"
}
# Chromium runs its processes in five apps of its own, all with one program, which the project builds (the target ImageFlowCEFHelper).
helpers() {
  # $1 Contents folder, $2 scratch folder, $3 the program as Xcode built it, which stays as it is for the next build
  local frameworks="$1/Frameworks" suffix helper sub minimum
  # That of the app, which Xcode wrote from MACOSX_DEPLOYMENT_TARGET.
  minimum="$(plutil -extract LSMinimumSystemVersion raw "$1/Info.plist")"
  cp -f "$3" "$2/helper"
  # As mac/build.sh does with the app's program: its dSYM has what points at the files of this build. Debug has no dSYM, and a debugger needs it there.
  if [[ "${IMAGEFLOW_CONFIGURATION:-development}" == release ]]; then strip -S "$2/helper"; fi
  # CEF's name for its library is as seen from the app's program; a helper is three folders deeper.
  install_name_tool -change "@executable_path/../Frameworks/$cef_name.framework/$cef_name" "@executable_path/../../../$cef_name.framework/$cef_name" "$2/helper"
  for suffix in '' ' (GPU)' ' (Renderer)' ' (Plugin)' ' (Alerts)'; do
    helper="ImageFlow Helper$suffix"
    sub="$frameworks/$helper.app/Contents"
    mkdir -p "$sub/MacOS"
    # A new file, as for esbuild.
    rm -f "$sub/MacOS/$helper"
    cp "$2/helper" "$sub/MacOS/$helper"
    cat > "$sub/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$helper</string>
<key>CFBundleName</key><string>$helper</string>
<key>LSMinimumSystemVersion</key><string>$minimum</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
  done
}
# The extension that draws the covers of books for the Finder, which Xcode has put into the app (the target ImageFlowThumbnail).
thumbnail_extension() {
  # $1 Contents folder
  # As the helpers' program. Debug keeps what a debugger needs.
  if [[ "${IMAGEFLOW_CONFIGURATION:-development}" == release ]]; then strip -S "$1/PlugIns/ImageFlowThumbnail.appex/Contents/MacOS/ImageFlowThumbnail"; fi
}
# Which app this is, in the property lists of the app, its helpers and its extension.
identity() {
  # $1 Contents folder
  node mac/identity.mjs "$1" "${IMAGEFLOW_CONFIGURATION:-development}"
  for helper in "$1/Frameworks/ImageFlow Helper"*.app; do codesign -fs - "$helper/Contents/MacOS/$(basename "$helper" .app)"; done
  # With its sandbox, without which macOS does not start it: a development build is not signed again (mac/sign.mjs).
  codesign -fs - --entitlements mac/entitlements/thumbnail-extension.plist "$1/PlugIns/ImageFlowThumbnail.appex"
}
# The browser's framework, copied when it is another one than before.
framework() {
  # $1 Contents folder, $2 scratch folder
  local frameworks="$1/Frameworks"
  mkdir -p "$frameworks"
  [[ -f "$2/.bundled-versions-$version" && -d "$frameworks/$cef_name.framework" ]] && return
  # ditto merges into an existing framework; replace it so stale files of an older CEF cannot survive.
  # The marks of other versions go too, or a build of an older checkout would keep this framework.
  rm -rf "$frameworks/$cef_name.framework" "$2"/.bundled-*
  # With a folder for its version, as frameworks of macOS are: CEF comes without, and Xcode does not take an app with such a one.
  local versions="$frameworks/$cef_name.framework/Versions" part
  ditto "$sdk/Release/$cef_name.framework" "$versions/A"
  ln -s A "$versions/Current"
  for part in "$cef_name" Resources Libraries; do ln -s "Versions/Current/$part" "$frameworks/$cef_name.framework/$part"; done
  touch "$2/.bundled-versions-$version"
}
cef_sdk() {
  archive="$PWD/.build/cef.tar.bz2"
  hash=45a375d112040bd5b1aa38df1dedb6152b5bc44fd5cf5ee5fca85a3050aa7647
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
}
# Sparkle, which installs updates: the archive of its release on GitHub (github.com/sparkle-project/Sparkle). The hash is the one GitHub has for it.
sparkle_sdk() {
  local hash=d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98 archive="$PWD/.build/sparkle-$sparkle_version.tar.xz" partial
  [[ -f "$sparkle/.verified-$hash" && -d "$sparkle/Sparkle.framework" ]] && return
  mkdir -p .build
  if [[ ! -f "$archive" ]] || [[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$hash" ]]; then
    partial="$archive.partial.$$"
    if ! curl --proto '=https' --tlsv1.2 --fail --location --retry 2 \
      "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/Sparkle-$sparkle_version.tar.xz" -o "$partial"; then
      rm -f "$partial"
      exit 1
    fi
    mv "$partial" "$archive"
  fi
  if ! echo "$hash  $archive" | shasum -a 256 -c -; then
    rm -f "$archive"
    exit 1
  fi
  rm -rf "$sparkle"
  mkdir -p "$sparkle"
  # bin: generate_keys and sign_update, for the owner (docs/development/native-release.md).
  tar -xJf "$archive" -C "$sparkle" ./Sparkle.framework ./LICENSE ./bin
  touch "$sparkle/.verified-$hash"
}
# In the app: Sparkle's library, the program that replaces the app and the one that shows its progress, for Apple silicon. Its XPC services are for sandboxed apps, and its
# headers for the compiler. Made in the scratch folder from the release in .build/sparkle, which stays as it was verified, and put into the app when it is whole and signed.
sparkle_framework() {
  # $1 Contents folder, $2 scratch folder
  local from="$sparkle/Sparkle.framework/Versions/B" made="$2/Sparkle.framework" to="$1/Frameworks/Sparkle.framework" part
  rm -rf "$made" "$to"
  mkdir -p "$made/Versions/B" "$1/Resources/licenses/Sparkle"
  ln -s B "$made/Versions/Current"
  for part in Sparkle Autoupdate Updater.app Resources; do
    ditto --arch arm64 "$from/$part" "$made/Versions/B/$part"
    ln -s "Versions/Current/$part" "$made/$part"
  done
  # Sparkle's own signature is ad hoc too, and seals the framework with the parts that are left out. Its two programs keep theirs. mac/sign.mjs signs all of it for a release.
  codesign -fs - "$made/Versions/B"
  codesign --verify --deep --strict "$made"
  ditto "$made" "$to"
  cp "$sparkle/LICENSE" "$1/Resources/licenses/Sparkle/LICENSE"
}
# What Help › Acknowledgements shows. After agent_helper and sparkle_framework, whose licences it reads.
acknowledgements() {
  # $1 Contents folder
  if [[ ! -d node_modules/esbuild ]]; then lacks "mac/bundle.sh: the app has no acknowledgements (no node_modules; run npm ci)"; return; fi
  node mac/acknowledgements.mjs "$1" "$sdk"
}
bundle() {
  # $1 Contents folder, $2 scratch folder, $3 the helpers' program
  mkdir -p "$1/Resources" "$2"
  framework "$1" "$2"
  template_compiler "$1"
  type_checker "$1"
  lightroom_plugin "$1"
  web_pages "$2"
  editor_app "$1" "$2"
  own_templates "$1"
  starters "$1"
  # Its package is built in one folder for all configurations, as it is the same program in each: one build at a time, until what the app gets is copied.
  /usr/bin/lockf -k .build/agent-helper.lock bash mac/bundle.sh agent-helper "$1"
  sparkle_framework "$1" "$2"
  acknowledgements "$1"
  helpers "$1" "$2" "$3"
  thumbnail_extension "$1"
  identity "$1"
  # SwiftPM's checkouts are read-only, and so were the licences copied from them. Squirrel in the Electron app, which installs this app in its place, gives up on a file
  # that it cannot write: it takes the quarantine off every file (mac/checks/handover.mjs, mac/checks/release.mjs).
  chmod -R u+w "$1"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  if ! command -v node >/dev/null; then echo "mac/bundle.sh: no node in $PATH. Install it with Homebrew or nvm, or add its folder to PATH in ~/.zprofile" >&2; exit 1; fi
  case "${1:-}" in
    # One at a time: builds of several configurations share what is downloaded, and none may find it half unpacked.
    sdk) generated; mkdir -p .build; /usr/bin/lockf -k .build/sdks.lock bash mac/bundle.sh fetch-sdks ;;
    bundle) mkdir -p .build; bundle "$2" "$3" "$4" ;;
    # For this script alone, which holds the lock.
    fetch-sdks) cef_sdk; sparkle_sdk ;;
    agent-helper) agent_helper "$2" ;;
    *) echo "Usage: mac/bundle.sh sdk | bundle CONTENTS SCRATCH HELPER" >&2; exit 2 ;;
  esac
fi
