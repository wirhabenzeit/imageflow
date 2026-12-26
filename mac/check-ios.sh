#!/bin/bash
# Verifies that the platform-independent core and SwiftUI modules compile cleanly for iPadOS (iOS 18 Simulator)
# with zero AppKit dependencies.
set -euo pipefail
cd "$(dirname "$0")/.."

sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
out=".build/ios-check"
rm -rf "$out"
mkdir -p "$out"
flags=(-sdk "$sdk" -target arm64-apple-ios18.0-simulator -parse-as-library -whole-module-optimization -Onone)

check_module() {
  # $1 name, $2 folder (`folder!exclude`), $3... imported modules
  local name=$1 sources=${2%%!*} without=${2#*!}
  shift 2
  local files=() uses=()
  if [[ "$without" != "$sources" ]]; then
    while IFS= read -r file; do files+=("$file"); done < <(find "$sources" -name '*.swift' ! -path "$sources/$without/*" | LC_ALL=C sort)
  else
    while IFS= read -r file; do files+=("$file"); done < <(find "$sources" -name '*.swift' | LC_ALL=C sort)
  fi
  for below in "$@"; do uses+=(-I "$out/$below"); done
  mkdir -p "$out/$name"
  echo "iOS check: $name (${#files[@]} files)"
  swiftc "${flags[@]}" -module-name "$name" ${uses[@]+"${uses[@]}"} \
    -emit-module -emit-module-path "$out/$name/$name.swiftmodule" \
    -emit-library -static -o "$out/$name/lib$name.a" "${files[@]}"
}

check_module ImageFlowBook mac/Sources/Book
check_module ImageFlowBookCore mac/Sources/BookCore
check_module ImageFlowPictures mac/Sources/Pictures
check_module ImageFlowNavigation mac/Sources/Navigation
check_module ImageFlowTemplateCompiler mac/Sources/TemplateCompiler ImageFlowBookCore
check_module ImageFlowBookRules mac/Sources/BookRules ImageFlowBook ImageFlowBookCore
check_module ImageFlowBookDocument mac/Sources/BookDocument ImageFlowBook
check_module ImageFlowAgents mac/Sources/Agents ImageFlowBookCore
check_module ImageFlowEditing mac/Sources/Editing ImageFlowBook ImageFlowBookCore ImageFlowBookRules
check_module ImageFlowBookTemplate mac/Sources/BookTemplate ImageFlowBook ImageFlowBookCore ImageFlowTemplateCompiler
check_module ImageFlowBookPages mac/Sources/BookPages ImageFlowBook ImageFlowBookCore ImageFlowPictures ImageFlowTemplateCompiler
check_module ImageFlowSync 'mac/Sources/Sync!CloudKit' ImageFlowBook ImageFlowBookCore ImageFlowBookRules
check_module ImageFlowSyncCloudKit mac/Sources/Sync/CloudKit ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules
check_module ImageFlowSyncSchedule mac/Sources/SyncSchedule ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowPictures
check_module ImageFlowLibrary mac/Sources/Library ImageFlowSyncSchedule ImageFlowSync ImageFlowPictures ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowTemplateCompiler
check_module ImageFlowSyncSetup mac/Sources/SyncSetup ImageFlowSyncSchedule ImageFlowSyncCloudKit ImageFlowSync ImageFlowBook ImageFlowBookCore ImageFlowBookRules ImageFlowPictures

if [[ -d mac/Sources/UI ]]; then
  check_module ImageFlowUI mac/Sources/UI ImageFlowLibrary ImageFlowTemplateCompiler ImageFlowBookCore ImageFlowBook ImageFlowBookRules ImageFlowEditing ImageFlowPictures ImageFlowSync ImageFlowSyncCloudKit ImageFlowSyncSchedule ImageFlowSyncSetup
fi

echo "All portable modules compiled cleanly for iPadOS (arm64-apple-ios18.0-simulator)."
