#!/bin/bash
# Builds .build/mac/ImageFlow.app, or with --release .build/mac-release/ImageFlow.app: the app as users get it, with the ID and the documents of the Electron app and without what
# is only for checks (mac/identity.mjs, CheckMode.swift). It is signed by mac/sign.mjs. Downloads and verifies CEF and Sparkle into .build/cef and .build/sparkle on first use.
# mac/ImageFlow.xcodeproj builds the same app in Xcode; what is in the bundle beside the program, both have from mac/bundle.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  '') export IMAGEFLOW_CONFIGURATION=development; out="$PWD/.build/mac"; define=() ;;
  --release) export IMAGEFLOW_CONFIGURATION=release; out="$PWD/.build/mac-release"; define=(-DIMAGEFLOW_RELEASE) ;;
  *) echo "Usage: mac/build.sh [--release]" >&2; exit 2 ;;
esac
node mac/update-key.mjs check "$IMAGEFLOW_CONFIGURATION"
source mac/bundle.sh
generated
canvas=(mac/Sources/Protocol/*.swift mac/Sources/Canvas/*.swift mac/Sources/Sidebar/*.swift mac/Sources/Assets/*.swift mac/Sources/Inspector/*.swift mac/Sources/Photos/*.swift)
# The book store, the document rules, the picture libraries and the template compiler are modules of their own, as in Package.swift: some of their names are also in the app's sources. They change
# seldom, so each is built only when its sources, its flags, the compiler or a module below it changed.
modules=.build/mac-modules
# -g: what a crash report needs for the file and the line (the dSYM below); the program itself is none the larger for it.
module_flags=(-O -g -whole-module-optimization -target arm64-apple-macosx15.0 -parse-as-library)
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
  # Two builds may run at once.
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
module ImageFlowLibrary mac/Sources/Library ImageFlowSyncSchedule ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowPictures ImageFlowTemplateCompiler & library=$!
wait $setup; wait $library
module ImageFlowUI mac/Sources/UI ImageFlowLibrary ImageFlowTemplateCompiler ImageFlowBookCore ImageFlowBook ImageFlowBookRules ImageFlowEditing ImageFlowPictures ImageFlowSync ImageFlowSyncCloudKit ImageFlowSyncSchedule ImageFlowSyncSetup & ui=$!
module ImageFlowAgentTools mac/Sources/AgentTools ImageFlowLibrary ImageFlowSyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowAgents ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowEditing ImageFlowPictures ImageFlowTemplateCompiler & tools=$!
wait $ui; wait $tools
module ImageFlowUpdates mac/Sources/Updates ImageFlowUI ImageFlowLibrary ImageFlowTemplateCompiler ImageFlowBookCore ImageFlowBook ImageFlowBookRules ImageFlowEditing ImageFlowPictures ImageFlowSync ImageFlowSyncCloudKit ImageFlowSyncSchedule ImageFlowSyncSetup
imports=()
for name in ImageFlowUpdates ImageFlowUI ImageFlowBookPages ImageFlowAgentTools ImageFlowSyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowAgentLink ImageFlowAgents ImageFlowBookTemplate ImageFlowLibrary ImageFlowTemplateCompiler ImageFlowEditing ImageFlowBookDocument ImageFlowBookRules ImageFlowBookCore ImageFlowBook ImageFlowPictures; do imports+=(-I "$modules/$name" "$modules/$name/lib$name.a"); done
app=(mac/Sources/App/*.swift mac/Sources/Navigation/*.swift mac/Sources/Editor/EditorEngine.swift)

cef_sdk
sparkle_sdk
contents="$out/ImageFlow.app/Contents"
frameworks="$contents/Frameworks"
mkdir -p "$contents/MacOS"
# Xcode writes it by itself, so it is not in `bundle`. Without it the app has no document type, and File › Open… is off.
app_plist "$contents"
bundle "$contents" "$out"
clang++ "${flags[@]}" -g ${define[@]+"${define[@]}"} -c mac/Sources/Editor/CEF/Bridge.mm -o "$out/Bridge.o"
swiftc -O -g ${define[@]+"${define[@]}"} -target arm64-apple-macosx15.0 -import-objc-header mac/Sources/Editor/CEF/Bridge.h \
  "${canvas[@]}" "${app[@]}" mac/Sources/Editor/CEF/*.swift "$out/Bridge.o" "${imports[@]}" \
 -F "$sparkle" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -F "$frameworks" -framework "$cef_name" -framework QuickLookUI -framework Metal -framework IOSurface -framework QuartzCore -lc++ -o "$contents/MacOS/ImageFlow"
# The debug information, beside the app and never in it: mac/release.mjs keeps that of a release with it, for crash reports. swiftc writes one next to the program when it
# links; if it did not, it is made from what the modules kept.
dsym="$out/ImageFlow.app.dSYM"
rm -rf "$dsym"
if [[ -d "$contents/MacOS/ImageFlow.dSYM" ]]; then mv "$contents/MacOS/ImageFlow.dSYM" "$dsym"; else dsymutil "$contents/MacOS/ImageFlow" -o "$dsym"; fi
# What points at the files of this build, which the dSYM has now. The names of the functions stay (mac/checks/release.mjs).
if [[ "$IMAGEFLOW_CONFIGURATION" == release ]]; then strip -S "$contents/MacOS/ImageFlow"; fi
