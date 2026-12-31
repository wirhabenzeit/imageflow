#!/bin/bash
# What the spike's app has beside its program: the built editor, books to open, and their templates compiled on this Mac. Needs `npm ci`.
set -euo pipefail
cd "$(dirname "$0")"
root=../..
rm -rf Resources; mkdir -p Resources/{books,templates}
node $root/mac/web/build.mjs --out Resources/editor
copy() { rsync -a --exclude '.*' --exclude node_modules "$1/" "Resources/books/$2/"; }
for b in starter calendar typography; do copy $root/sample/$b $b; mkdir -p Resources/books/$b/photos; cp $root/sample/shared/photos/* Resources/books/$b/photos/; done
copy $root/tests/fixtures/field-notes field-notes
copy $root/tests/fixtures/spread-starter spread-starter
swift run --quiet compile $root/node_modules/@esbuild/darwin-arm64/bin/esbuild Resources/templates Resources/books/*/template
