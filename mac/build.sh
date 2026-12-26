#!/bin/bash
# Builds .build/mac/ImageFlow.app with the CEF editor, or with `--webkit` .build/mac-webkit/ImageFlow.app with the
# WebKit editor. Downloads and verifies the CEF binary distribution into .build/cef on first use.
# mac/ImageFlow.xcodeproj builds the same app in Xcode; what is in the bundle beside the program, both have from mac/bundle.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
source mac/bundle.sh
generated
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
module ImageFlowLibrary mac/Sources/Library ImageFlowSyncSchedule ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowPictures ImageFlowTemplateCompiler & library=$!
wait $setup; wait $library
module ImageFlowUI mac/Sources/UI ImageFlowLibrary ImageFlowTemplateCompiler ImageFlowBookCore ImageFlowBook ImageFlowBookRules ImageFlowEditing ImageFlowPictures ImageFlowSync ImageFlowSyncCloudKit ImageFlowSyncSchedule ImageFlowSyncSetup & ui=$!
module ImageFlowAgentTools mac/Sources/AgentTools ImageFlowLibrary ImageFlowSyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowAgents ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowEditing ImageFlowPictures ImageFlowTemplateCompiler & tools=$!
wait $ui; wait $tools
imports=()
for name in ImageFlowUI ImageFlowBookPages ImageFlowAgentTools ImageFlowSyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowAgentLink ImageFlowAgents ImageFlowBookTemplate ImageFlowLibrary ImageFlowTemplateCompiler ImageFlowEditing ImageFlowBookDocument ImageFlowBookRules ImageFlowBookCore ImageFlowBook ImageFlowPictures; do imports+=(-I "$modules/$name" "$modules/$name/lib$name.a"); done
app=(mac/Sources/App/*.swift mac/Sources/Navigation/*.swift mac/Sources/Editor/EditorEngine.swift)
if [[ "${1:-}" == "--webkit" ]]; then
  contents=.build/mac-webkit/ImageFlow.app/Contents
  mkdir -p "$contents/MacOS"
  template_compiler "$contents"
  type_checker "$contents"
  lightroom_plugin "$contents"
  app_plist "$contents"
  /usr/libexec/PlistBuddy -c 'Add :NSAppTransportSecurity:NSAllowsLocalNetworking bool true' "$contents/Info.plist"
  swiftc -O -D IMAGEFLOW_WEBKIT -target arm64-apple-macosx15.0 -framework WebKit -framework QuickLookUI "${canvas[@]}" "${app[@]}" mac/Sources/Editor/WebKit/*.swift "${imports[@]}" \
    -o "$contents/MacOS/ImageFlow"
  exit
fi

cef_sdk
out="$PWD/.build/mac"
contents="$out/ImageFlow.app/Contents"
frameworks="$contents/Frameworks"
mkdir -p "$contents/MacOS"
bundle "$contents" "$out"
# Xcode writes it by itself, so it is not in `bundle`. Without it the app has no document type, and File › Open… is off.
app_plist "$contents"
clang++ "${flags[@]}" -c mac/Sources/Editor/CEF/Bridge.mm -o "$out/Bridge.o"
swiftc -O -D IMAGEFLOW_CEF -target arm64-apple-macosx15.0 -import-objc-header mac/Sources/Editor/CEF/Bridge.h \
  "${canvas[@]}" "${app[@]}" mac/Sources/Editor/CEF/*.swift "$out/Bridge.o" "${imports[@]}" \
  -F "$frameworks" -framework "$cef_name" -framework QuickLookUI -framework Metal -framework IOSurface -framework QuartzCore -lc++ -o "$contents/MacOS/ImageFlow"
