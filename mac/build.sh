#!/bin/bash
# Builds .build/mac/ImageFlow.app with the CEF editor, or with `--webkit` .build/mac-webkit/ImageFlow.app with the
# WebKit editor. Downloads and verifies the CEF binary distribution into .build/cef on first use.
set -euo pipefail
cd "$(dirname "$0")/.."
# The generated Swift must be what the message schemas say: a stale file compiles, and then drops messages.
if [[ -d node_modules/esbuild ]]; then node scripts/generate-service-protocol.mjs --check; node scripts/generate-mcp-contract.mjs --check
else echo "mac/build.sh: not checked whether the generated Swift is up to date (no node_modules/esbuild; run npm ci)" >&2; fi
# The document service's bundles, which it would otherwise make itself as the first window opens.
if [[ -d node_modules/esbuild ]]; then node mac/service/build.mjs; fi
canvas=(mac/Sources/Protocol/*.swift mac/Sources/Canvas/*.swift mac/Sources/Sidebar/*.swift mac/Sources/Assets/*.swift mac/Sources/Inspector/*.swift mac/Sources/Photos/*.swift)
# The book store, the document rules, the picture libraries and the template compiler are modules of their own, as in Package.swift: some of their names are also in the app's sources. They change
# seldom, so each is built only when its sources, its flags, the compiler or a module below it changed. Both editors link the same ones.
modules=.build/mac-modules
module_flags=(-O -whole-module-optimization -target arm64-apple-macosx15.0 -parse-as-library)
compiler="$(swiftc --version 2>/dev/null)"
module() {
  # $1 name, $2 folder of its sources (`folder!name`: without what is in folder/name), $3… the modules it imports
  local name=$1 sources=${2%%!*} without=${2#*!} out="$modules/$1" digest file below
  shift 2
  local files=() uses=()
  while IFS= read -r file; do files+=("$file"); done < <(find "$sources" -name '*.swift' ! -path "$sources/$without/*" | LC_ALL=C sort)
  for below in "$@"; do uses+=(-I "$modules/$below"); done
  digest="$({ echo "$compiler" "${module_flags[@]}"; shasum -a 256 "${files[@]}"; for below in "$@"; do cat "$modules/$below/digest"; done; } | shasum -a 256)"
  [[ "$(cat "$out/digest" 2>/dev/null)" == "$digest" && -f "$out/lib$name.a" && -f "$out/$name.swiftmodule" ]] && return
  # The builds for the two editors may run at once.
  mkdir -p "$modules"
  local new="$(mktemp -d "$modules/$name.new.XXXXXX")"
  swiftc "${module_flags[@]}" -module-name "$name" ${uses[@]+"${uses[@]}"} -emit-module -emit-module-path "$new/$name.swiftmodule" \
    -emit-library -static -o "$new/lib$name.a" "${files[@]}" || { rm -rf "$new"; exit 1; }
  echo "$digest" > "$new/digest"
  # Only a whole one gets its name.
  rm -rf "$out"
  mv "$new" "$out"
}
module ImageFlowBook mac/Sources/Book & book=$!
module ImageFlowBookCore mac/Sources/BookCore & core=$!
module ImageFlowPictures mac/Sources/Pictures & pictures=$!
wait $book; wait $core
module ImageFlowTemplateCompiler mac/Sources/TemplateCompiler ImageFlowBookCore & compiling=$!
module ImageFlowBookRules mac/Sources/BookRules ImageFlowBook ImageFlowBookCore & rules=$!
module ImageFlowBookDocument mac/Sources/BookDocument ImageFlowBook & document=$!
module ImageFlowAgents mac/Sources/Agents ImageFlowBookCore & agents=$!
wait $rules; wait $document; wait $pictures; wait $compiling; wait $agents
module ImageFlowEditing mac/Sources/Editing ImageFlowBook ImageFlowBookCore ImageFlowBookRules & editing=$!
module ImageFlowBookTemplate mac/Sources/BookTemplate ImageFlowBook ImageFlowBookCore ImageFlowTemplateCompiler & template=$!
module ImageFlowBookPages mac/Sources/BookPages ImageFlowBook ImageFlowBookCore ImageFlowPictures ImageFlowTemplateCompiler & pages=$!
module ImageFlowAgentLink mac/Sources/AgentLink ImageFlowAgents ImageFlowBookCore & link=$!
module ImageFlowSync 'mac/Sources/Sync!CloudKit' ImageFlowBook ImageFlowBookCore ImageFlowBookRules & sync=$!
wait $editing; wait $template; wait $pages; wait $link; wait $sync
module ImageFlowSyncCloudKit mac/Sources/Sync/CloudKit ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules & cloud=$!
module ImageFlowSyncSchedule mac/Sources/SyncSchedule ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowPictures & schedule=$!
wait $cloud; wait $schedule
module ImageFlowSyncSetup mac/Sources/SyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowPictures & setup=$!
wait $setup
module ImageFlowAgentTools mac/Sources/AgentTools ImageFlowSyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowAgents ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowEditing ImageFlowPictures ImageFlowTemplateCompiler
imports=()
for name in ImageFlowBookPages ImageFlowAgentTools ImageFlowSyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowAgentLink ImageFlowAgents ImageFlowBookTemplate ImageFlowTemplateCompiler ImageFlowEditing ImageFlowBookDocument ImageFlowBookRules ImageFlowBookCore ImageFlowBook ImageFlowPictures; do imports+=(-I "$modules/$name" "$modules/$name/lib$name.a"); done
app=(mac/Sources/App/*.swift mac/Sources/Navigation/*.swift mac/Sources/Editor/EditorEngine.swift)
# Books are documents of the app. The type is the Electron app's (scripts/package-mac.mjs). Until this app replaces that one it only
# imports the type and ranks behind it: as an owner a build of a checkout could be what a book opens in from the Finder.
document_types='<key>CFBundleDocumentTypes</key><array><dict>
<key>CFBundleTypeName</key><string>ImageFlow Book</string><key>CFBundleTypeRole</key><string>Editor</string><key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>ch.wirhabenzeit.imageflow.book</string></array><key>LSTypeIsPackage</key><true/>
<key>NSDocumentClass</key><string>BookDocument</string></dict></array>
<key>UTImportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>ch.wirhabenzeit.imageflow.book</string><key>UTTypeDescription</key><string>ImageFlow Book</string>
<key>UTTypeConformsTo</key><array><string>com.apple.package</string></array>
<key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>imageflow</string></array></dict></dict></array>'
# The program that compiles templates (mac/Sources/TemplateCompiler), as npm ci installed it: the binary the Electron app ships too.
# The Swift side speaks the protocol of one version of it, so another one is not put into the app.
template_compiler() {
  # $1 Contents folder
  local binary=node_modules/@esbuild/darwin-arm64/bin/esbuild wanted found
  # A new file, not new bytes in the old one: macOS ends a program whose file was written over.
  rm -f "$1/Helpers/esbuild"
  if [[ ! -x "$binary" ]]; then echo "mac/build.sh: the app has no template compiler (no $binary; run npm ci)" >&2; return; fi
  wanted="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' mac/Sources/TemplateCompiler/EsbuildTemplateCompiler.swift)"
  found="$("$binary" --version)"
  if [[ "$found" != "$wanted" ]]; then echo "mac/build.sh: node_modules has esbuild $found, and mac/Sources/TemplateCompiler is written for $wanted" >&2; exit 1; fi
  mkdir -p "$1/Helpers"
  cp "$binary" "$1/Helpers/esbuild"
}
# The program that checks the types of templates (NativeTypeChecker.swift), Microsoft's own build from npm, whose checksum package-lock.json has, and the declarations
# it checks against: TypeScript's libraries, the React the app gives templates and the `imageflow` of this checkout.
type_checker() {
  # $1 Contents folder
  local package=node_modules/@typescript/typescript-darwin-arm64 types="$1/Resources/template-types" wanted found folder
  rm -rf "$1/Helpers/tsc" "$1/Helpers/lib.d.ts" "$types"
  if [[ ! -x "$package/lib/tsc" ]]; then echo "mac/build.sh: the app has no template type checker (no $package; run npm ci)" >&2; return; fi
  wanted="Version $(sed -n 's/.*static let version = "\(.*\)".*/\1/p' mac/Sources/TemplateCompiler/NativeTypeChecker.swift)"
  found="$("$package/lib/tsc" --version)"
  if [[ "$found" != "$wanted" ]]; then echo "mac/build.sh: node_modules has TypeScript $found, and mac/Sources/TemplateCompiler is written for $wanted" >&2; exit 1; fi
  mkdir -p "$1/Helpers" "$types"/{imageflow,react,csstype,lib}
  cp "$package/lib/tsc" "$1/Helpers/tsc"
  cp "$package"/{LICENSE,NOTICE.txt} "$package"/lib/*.d.ts "$types/lib"
  # It does not start without this file beside it, which it does not read. A link, since a file that is no program cannot be signed there.
  ln -sf ../Resources/template-types/lib/lib.d.ts "$1/Helpers/lib.d.ts"
  cp authoring/*.d.ts "$types/imageflow"
  for folder in @types/react csstype; do cp "node_modules/$folder"/{LICENSE,package.json,*.d.ts} "$types/${folder##*/}"; done
}
# The built editor app, in which the app runs templates (mac/Sources/App/TemplatePages.swift). A copy, so that the app has it wherever it is.
editor_app() {
  # $1 Contents folder
  rm -rf "$1/Resources/editor"
  if [[ ! -f dist/index.html ]]; then echo "mac/build.sh: the app has no editor (no dist/index.html; run npm run build)" >&2; return; fi
  mkdir -p "$1/Resources/editor"
  cp -R dist/index.html dist/assets "$1/Resources/editor"
  # What connects its page to the app (mac/Sources/BookPages/EditorPage.swift).
  cp mac/service/page-host.generated.js "$1/Resources/editor/page-host.js"
  cp mac/service/editor-bridge.js mac/service/live-editor.mjs mac/service/presentation-bridge.js "$1/Resources/editor/"
}
# The hashes of the templates ImageFlow ships or has shipped: they may reach the sites they declare (mac/Sources/App/BookSites.swift).
own_templates() {
  # $1 Contents folder
  mkdir -p "$1/Resources"
  node --input-type=module -e 'import { readFile } from "node:fs/promises"; import { builtInHashes, releasedFile } from "./scripts/released-templates.mjs";
    const released = Object.keys(JSON.parse(await readFile(releasedFile, "utf8")).templates), current = (await builtInHashes()).map(({ hash }) => hash);
    console.log(JSON.stringify([...new Set([...released, ...current])].sort()));' > "$1/Resources/own-templates.json"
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
  local package=mac/AgentHelper built=.build/mac-agent-helper name
  # Exactly the versions in its Package.resolved. The first build fetches them.
  swift build -c release --package-path "$package" --scratch-path "$built" --product imageflow-mcp --force-resolved-versions
  mkdir -p "$1/Helpers" "$1/Resources"
  # A new file, as for esbuild.
  rm -rf "$1/Helpers/imageflow-mcp" "$1/Resources"/{agents,skills,licenses}
  strip -x -o "$1/Helpers/imageflow-mcp" "$built/release/imageflow-mcp"
  codesign -fs - "$1/Helpers/imageflow-mcp"
  cp -R mac/Sources/Agents/Resources "$1/Resources/agents"
  cp -R skills "$1/Resources/skills"
  # Of the packages the MCP target of the SDK names.
  for name in swift-sdk swift-log swift-crypto swift-system Yams; do
    mkdir -p "$1/Resources/licenses/$name"
    find "$built/checkouts/$name" -maxdepth 1 \( -iname 'license*' -o -iname 'notice*' \) -exec cp {} "$1/Resources/licenses/$name" \;
  done
  # Built into Yams, which does not have its licence.
  cp -R "$package/licenses/libyaml" "$1/Resources/licenses/libyaml"
}
app_version="$(sed -n 's/^  "version": "\(.*\)",$/\1/p' package.json)"
plist() {
  # $1 Contents folder, $2 executable, $3 bundle id suffix, $4 extra keys
  cat > "$1/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>ch.wirhabenzeit.imageflow.native$3</string>
<key>CFBundleExecutable</key><string>$2</string>
<key>CFBundleName</key><string>$2</string>
<key>CFBundleShortVersionString</key><string>$app_version</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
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
  template_compiler "$contents"
  type_checker "$contents"
  lightroom_plugin "$contents"
  plist "$contents" ImageFlow '' "$document_types<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>"
  swiftc -O -D IMAGEFLOW_WEBKIT -target arm64-apple-macosx15.0 -framework WebKit -framework QuickLookUI "${canvas[@]}" "${app[@]}" mac/Sources/Editor/WebKit/*.swift "${imports[@]}" \
    -o "$contents/MacOS/ImageFlow"
  exit
fi

sdk="$PWD/.build/cef"
archive="$PWD/.build/cef.tar.bz2"
version='158.0.7+g8900448+chromium-158.0.8127.108'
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
out="$PWD/.build/mac"
contents="$out/ImageFlow.app/Contents"
frameworks="$contents/Frameworks"
name="Chromium Embedded Framework"
mkdir -p "$contents/MacOS" "$frameworks"
if [[ ! -f "$out/.bundled-$version" ]]; then
  # ditto merges into an existing framework; replace it so stale files of an older CEF cannot survive.
  # The marks of other versions go too, or a build of an older checkout would keep this framework.
  rm -rf "$frameworks/$name.framework" "$out"/.bundled-*
  ditto "$sdk/Release/$name.framework" "$frameworks/$name.framework"
  touch "$out/.bundled-$version"
fi
template_compiler "$contents"
type_checker "$contents"
lightroom_plugin "$contents"
editor_app "$contents"
own_templates "$contents"
agent_helper "$contents"
plist "$contents" ImageFlow '' "$document_types"
flags=(-O2 -mmacosx-version-min=15.0 -std=c++20 -fobjc-arc -I"$sdk")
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
swiftc -O -D IMAGEFLOW_CEF -target arm64-apple-macosx15.0 -import-objc-header mac/Sources/Editor/CEF/Bridge.h \
  "${canvas[@]}" "${app[@]}" mac/Sources/Editor/CEF/*.swift "$out/Bridge.o" "${imports[@]}" \
  -F "$frameworks" -framework "$name" -framework QuickLookUI -framework Metal -framework IOSurface -framework QuartzCore -lc++ -o "$contents/MacOS/ImageFlow"
