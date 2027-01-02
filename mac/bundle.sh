#!/bin/bash
# What the targets of mac/ImageFlow.xcodeproj cannot compile or copy themselves. The script phases of the project run this, in Xcode and in mac/build.sh, which builds that project:
#   bundle.sh sdk                      CEF and Sparkle, downloaded and verified into .build/cef and .build/sparkle on first use, with the parts of them that the app gets
#   bundle.sh generated LIST           stops the build when a generated file of the checkout is not what its source says
#   bundle.sh agent-helper OUT LIST    the program agents start, with the licences of its packages, into OUT
#   bundle.sh pages APP SCRATCH        what the pages load
#   bundle.sh template-tools APP SCRATCH
#                                      what compiles templates and checks their types
#   bundle.sh starters APP SCRATCH     the templates of New Book
#   bundle.sh acknowledgements APP SCRATCH HELPER
#                                      the licences; HELPER is the OUT of agent-helper
# APP is the Contents folder of the app, SCRATCH a folder of the target and configuration alone. Each step writes LIST, or SCRATCH/STEP.d: the files it read (mac/dependencies.mjs),
# so that Xcode runs it again when one of them has changed, or this script, and only then. Each removes what it made before.
# The project has all else: what it compiles, the property lists, the icons, and what it copies as it is.
# IMAGEFLOW_CONFIGURATION is release for the app that users get, and development, or not set, for any other.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# Xcode gives a script phase the settings of its target as its environment, which would reach the packages and programs that this builds: only what is needed of it goes on. Node is
# where the login shell has it, or Homebrew, or nvm's default. Never an interactive shell (-i): what .zshrc does for one can wait for a terminal, or fail.
if [[ -n "${XCODE_PRODUCT_BUILD_VERSION:-}" ]]; then
  path="$(/bin/zsh -lc 'path+=(/opt/homebrew/bin /usr/local/bin); nvm="${NVM_DIR:-$HOME/.nvm}/nvm.sh"; command -v node >/dev/null || [[ ! -s $nvm ]] || . $nvm; print -r -- $PATH' 2>/dev/null </dev/null | tail -1 || true)"
  exec env -i IMAGEFLOW_CONFIGURATION="${IMAGEFLOW_CONFIGURATION:-development}" HOME="$HOME" TMPDIR="$TMPDIR" DEVELOPER_DIR="$DEVELOPER_DIR" SDKROOT="$SDKROOT" PATH="${path:-$PATH}" bash mac/bundle.sh "$@"
fi
sdk="$PWD/.build/cef"
version='158.0.7+g8900448+chromium-158.0.8127.108'
cef_name="Chromium Embedded Framework"
sparkle="$PWD/.build/sparkle"
sparkle_version=2.11.1

# Something is not installed or built: a development build goes without it, and the step lists it all the same, so that Xcode runs it again when it is there. A release build fails.
lacks() {
  echo "$1" >&2
  if [[ "${IMAGEFLOW_CONFIGURATION:-development}" == release ]]; then exit 1; fi
}
# $1 LIST, and the files and folders that a step read. This script is an input that the project names.
read_from() { node mac/dependencies.mjs "$@"; }

generated() {
  # $1 LIST
  local schema=''
  node scripts/generate-version.mjs --check
  # The generated Swift must be what the message schemas say: a stale file compiles, and then drops messages.
  if [[ -d node_modules/esbuild ]]; then schema="$(node scripts/generate-page-protocol.mjs --check --inputs)"
  else echo "mac/bundle.sh: not checked whether the generated Swift is up to date (no node_modules/esbuild; run npm ci)" >&2; fi
  # shellcheck disable=SC2086
  read_from "$1" package.json mac/Config/Version.xcconfig mac/identity.mjs mac/update-key.mjs scripts/generate-version.mjs scripts/generate-page-protocol.mjs scripts/page-protocol-swift.mjs \
    node_modules/.package-lock.json $schema
  # What the project names as the output of this step, which makes nothing: without one, Xcode runs it in every build.
  touch "${1%.d}.checked"
}
# All that the pages load (mac/web/build.mjs), built in the scratch folder, so that a build which runs at the same time, or `npm run build`, has its own, and copied into the app, which
# has exactly that (mac/Sources/BookPages/BuiltPages.swift): the sheet that is edited, the presentation, and the page that draws sheets, in which the app runs templates.
pages() {
  # $1 APP, $2 SCRATCH
  local options=() to="$1/Resources/editor"
  rm -rf "$to"
  # A release has no handle for checks in the page.
  if [[ "${IMAGEFLOW_CONFIGURATION:-development}" == release ]]; then options=(--release); fi
  if [[ ! -d node_modules/esbuild || ! -d node_modules/vite ]]; then rm -rf "$2/editor"; read_from "$2/pages.d" node_modules/{esbuild,vite}/package.json; lacks "mac/bundle.sh: the app has no editor: its pages are not built (no node_modules; run npm ci)"; return; fi
  node mac/web/build.mjs --out "$2/editor" --dependencies "$2/pages.d" ${options[@]+"${options[@]}"}
  mkdir -p "$1/Resources"
  cp -R "$2/editor" "$to"
}
# The program that compiles templates (mac/Sources/TemplateCompiler), as npm ci installed it.
# The Swift side speaks the protocol of one version of it, so another one is not put into the app.
template_compiler() {
  # $1 APP
  local binary=node_modules/@esbuild/darwin-arm64/bin/esbuild wanted found
  # A new file, not new bytes in the old one: macOS ends a program whose file was written over.
  rm -f "$1/Helpers/esbuild"
  if [[ ! -x "$binary" ]]; then lacks "mac/bundle.sh: the app has no template compiler (no $binary; run npm ci)"; return; fi
  wanted="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' mac/Sources/TemplateCompiler/EsbuildTemplateCompiler.swift)"
  found="$("$binary" --version)"
  if [[ "$found" != "$wanted" ]]; then echo "mac/bundle.sh: node_modules has esbuild $found, and mac/Sources/TemplateCompiler is written for $wanted" >&2; exit 1; fi
  cp "$binary" "$1/Helpers/esbuild"
}
# The program that checks the types of templates (NativeTypeChecker.swift), Microsoft's own build from npm, whose checksum package-lock.json has, and the declarations
# it checks against: TypeScript's libraries, the React the app gives templates and the `imageflow` of this checkout.
type_checker() {
  # $1 APP
  local package=node_modules/@typescript/typescript-darwin-arm64 types="$1/Resources/template-types" wanted found folder
  rm -rf "$1/Helpers/tsc" "$1/Helpers/lib.d.ts" "$types"
  if [[ ! -x "$package/lib/tsc" ]]; then lacks "mac/bundle.sh: the app has no template type checker (no $package; run npm ci)"; return; fi
  wanted="Version $(sed -n 's/.*static let version = "\(.*\)".*/\1/p' mac/Sources/TemplateCompiler/NativeTypeChecker.swift)"
  found="$("$package/lib/tsc" --version)"
  if [[ "$found" != "$wanted" ]]; then echo "mac/bundle.sh: node_modules has TypeScript $found, and mac/Sources/TemplateCompiler is written for $wanted" >&2; exit 1; fi
  mkdir -p "$types"/{imageflow,react,csstype,lib}
  cp "$package/lib/tsc" "$1/Helpers/tsc"
  cp "$package"/{LICENSE,NOTICE.txt} "$package"/lib/*.d.ts "$types/lib"
  # It does not start without this file beside it, which it does not read. A link, since a file that is no program cannot be signed there.
  ln -sf ../Resources/template-types/lib/lib.d.ts "$1/Helpers/lib.d.ts"
  cp authoring/*.d.ts "$types/imageflow"
  # Whole: they are written into books too, byte for byte as the Electron app writes them (mac/Sources/TemplateBundles/AuthoringSDK.swift).
  for folder in @types/react csstype; do cp -R "node_modules/$folder/" "$types/${folder##*/}"; done
}
template_tools() {
  # $1 APP, $2 SCRATCH
  mkdir -p "$1/Helpers"
  template_compiler "$1"
  type_checker "$1"
  read_from "$2/template-tools.d" authoring mac/Sources/TemplateCompiler/EsbuildTemplateCompiler.swift mac/Sources/TemplateCompiler/NativeTypeChecker.swift node_modules/.package-lock.json \
    node_modules/@esbuild/darwin-arm64 node_modules/@typescript/typescript-darwin-arm64 node_modules/@types/react node_modules/csstype
}
# The templates that New Book offers (mac/Sources/App/AppTemplates.swift), without what belongs to this checkout: a new book gets the declarations of `type_checker` beside them. With them
# the hashes of the templates ImageFlow ships or has shipped, which may reach the sites they declare (mac/Sources/OpenBook/BookSites.swift).
starters() {
  # $1 APP, $2 SCRATCH
  local folder to="$1/Resources/starters" templates=()
  rm -rf "$to"
  mkdir -p "$to"
  cp sample/starters.json "$to/"
  for folder in $(sed -n 's/.*"folder": "\([a-z-]*\)".*/\1/p' sample/starters.json); do
    mkdir -p "$to/$folder"
    rsync -a --exclude '.*' --exclude node_modules "sample/$folder/template" "$to/$folder/"
    templates+=("sample/$folder/template")
  done
  node --input-type=module -e 'import { readFile } from "node:fs/promises"; import { builtInHashes, releasedFile } from "./scripts/released-templates.mjs";
    const released = Object.keys(JSON.parse(await readFile(releasedFile, "utf8")).templates), current = (await builtInHashes()).map(({ hash }) => hash);
    console.log(JSON.stringify([...new Set([...released, ...current])].sort()));' > "$1/Resources/own-templates.json"
  read_from "$2/starters.d" sample/starters.json sample/released-templates.json scripts/released-templates.mjs scripts/template-hash.mjs "${templates[@]}"
}
# The program agents start (mac/AgentHelper), and the licences of every package that it is resolved with. A package of its own, so that the app has none of these. It is the same program in
# each configuration, built in one folder for all: one build at a time, until what this target gets is copied.
agent_helper() {
  # $1 OUT, $2 LIST
  local package=mac/AgentHelper built=.build/mac-agent-helper name names
  # Exactly the versions in its Package.resolved. The first build fetches them.
  swift build -c release --package-path "$package" --scratch-path "$built" --product imageflow-mcp --force-resolved-versions
  rm -rf "$1"
  mkdir -p "$1/licenses"
  strip -x -o "$1/imageflow-mcp" "$built/release/imageflow-mcp"
  codesign -fs - "$1/imageflow-mcp"
  # SwiftPM names a checkout by the end of its address; the folder of checkouts itself may still have packages of an earlier version.
  names="$(sed -n 's/.*"location" : ".*\/\([^/"]*\)".*/\1/p' "$package/Package.resolved" | sed 's/\.git$//')"
  if [[ -z "$names" ]]; then echo "mac/bundle.sh: no packages found in $package/Package.resolved" >&2; exit 1; fi
  for name in $names; do
    mkdir -p "$1/licenses/$name"
    find "$built/checkouts/$name" -maxdepth 1 \( -iname 'license*' -o -iname 'licence*' -o -iname 'copying*' -o -iname 'notice*' \) -exec cp {} "$1/licenses/$name" \;
    if [[ -z "$(ls "$1/licenses/$name")" ]]; then echo "mac/bundle.sh: the package $name has no licence" >&2; exit 1; fi
  done
  # Built into Yams, which does not have its licence.
  cp -R "$package/licenses/libyaml" "$1/licenses/libyaml"
  # SwiftPM's checkouts are read-only, and so are the licences copied from them. Squirrel in the Electron app, which installs this app in its place, gives up on a file that it cannot
  # write: it takes the quarantine off every file (mac/checks/handover.mjs, mac/checks/release.mjs).
  chmod -R u+w "$1"
  # Its sources are its own and those of the modules that it has of the app, as mac/Package.swift says which.
  # shellcheck disable=SC2046
  read_from "$2" "$package/Package.swift" "$package/Package.resolved" "$package/Sources" "$package/licenses" mac/Package.swift \
    $(swift package --package-path mac --scratch-path "$built" dump-package | node -e 'const { products, targets } = JSON.parse(require("fs").readFileSync(0, "utf8")), found = new Set();
      const add = (name) => { const target = targets.find((one) => one.name === name); if (!target || found.has(target)) return; found.add(target); target.dependencies.forEach(({ byName, target: own }) => add((byName ?? own ?? [])[0])); };
      products.find(({ name }) => name === "ImageFlowAgentLink").targets.forEach(add);
      console.log([...found].map(({ path }) => "mac/" + path).join("\n"));')
}
# What the app says of software that is not ImageFlow's own: the licences, and what Help › Acknowledgements shows.
acknowledgements() {
  # $1 APP, $2 SCRATCH, $3 the folder of agent_helper
  local to="$1/Resources/licenses"
  rm -rf "$to" "$1/Resources/Acknowledgements.txt"
  mkdir -p "$to/Sparkle"
  cp -R "$3/licenses/" "$to"
  cp "$sparkle/LICENSE" "$to/Sparkle/LICENSE"
  if [[ ! -d node_modules/esbuild ]]; then read_from "$2/acknowledgements.d" node_modules/esbuild/package.json; lacks "mac/bundle.sh: the app has no acknowledgements (no node_modules; run npm ci)"; return; fi
  node mac/acknowledgements.mjs "$1" "$sdk" "$2/acknowledgements.d"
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
# What the app and its helpers get of CEF. The framework has a folder for its version, as frameworks of macOS are: CEF comes without, and Xcode does not take an app with such a one.
# And a description of it for the linker, for the helpers: CEF's name for its library is as seen from the app's program, and a helper is three folders deeper.
cef_parts() {
  local made="$sdk/for-app" stub="$sdk/for-helpers/$cef_name.framework" versions part
  [[ -f "$sdk/.parts-1" ]] && return
  rm -rf "$made" "$sdk/for-helpers"
  versions="$made/$cef_name.framework/Versions"
  # Blocks are shared with the release, which is large.
  mkdir -p "$versions" "$stub"
  cp -Rc "$sdk/Release/$cef_name.framework" "$versions/A"
  ln -s A "$versions/Current"
  for part in "$cef_name" Resources Libraries; do ln -s "Versions/Current/$part" "$made/$cef_name.framework/$part"; done
  xcrun tapi stubify "$sdk/Release/$cef_name.framework/$cef_name" -o "$stub/$cef_name.tbd"
  sed -i '' "s|@executable_path/../Frameworks/$cef_name.framework|@executable_path/../../../$cef_name.framework|" "$stub/$cef_name.tbd"
  grep -qF "@executable_path/../../../$cef_name.framework" "$stub/$cef_name.tbd"
  touch "$sdk/.parts-1"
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
# headers for the compiler. Made from the release, which stays as it was verified.
sparkle_parts() {
  local from="$sparkle/Sparkle.framework/Versions/B" made="$sparkle/for-app/Sparkle.framework" part
  [[ -f "$sparkle/.parts-1" ]] && return
  rm -rf "$sparkle/for-app"
  mkdir -p "$made/Versions/B"
  ln -s B "$made/Versions/Current"
  for part in Sparkle Autoupdate Updater.app Resources; do
    ditto --arch arm64 "$from/$part" "$made/Versions/B/$part"
    ln -s "Versions/Current/$part" "$made/$part"
  done
  # Sparkle's own signature is ad hoc too, and seals the framework with the parts that are left out. Its two programs keep theirs. mac/sign.mjs signs all of it for a release.
  codesign -fs - "$made/Versions/B"
  codesign --verify --deep --strict "$made"
  touch "$sparkle/.parts-1"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  if ! command -v node >/dev/null; then echo "mac/bundle.sh: no node in $PATH. Install it with Homebrew or nvm, or add its folder to PATH in ~/.zprofile" >&2; exit 1; fi
  mkdir -p .build
  case "${1:-}" in
    # One at a time: builds of several configurations share what is downloaded, and none may find it half unpacked. fetch-sdks is for this script alone, which holds the lock.
    sdk) /usr/bin/lockf -k .build/sdks.lock bash mac/bundle.sh fetch-sdks ;;
    fetch-sdks) cef_sdk; cef_parts; sparkle_sdk; sparkle_parts ;;
    generated) generated "$2" ;;
    agent-helper)
      # As for the SDKs.
      if [[ -z "${IMAGEFLOW_HELPER_LOCKED:-}" ]]; then IMAGEFLOW_HELPER_LOCKED=1 exec /usr/bin/lockf -k .build/agent-helper.lock bash mac/bundle.sh "$@"; fi
      agent_helper "$2" "$3" ;;
    pages) pages "$2" "$3" ;;
    template-tools) template_tools "$2" "$3" ;;
    starters) starters "$2" "$3" ;;
    acknowledgements) acknowledgements "$2" "$3" "$4" ;;
    *) echo "Usage: mac/bundle.sh sdk | generated LIST | agent-helper OUT LIST | pages APP SCRATCH | template-tools APP SCRATCH | starters APP SCRATCH | acknowledgements APP SCRATCH HELPER" >&2; exit 2 ;;
  esac
fi
