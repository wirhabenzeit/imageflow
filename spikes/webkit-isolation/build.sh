#!/bin/sh
set -e
cd "$(dirname "$0")" && mkdir -p out
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos15.0 main.swift -o out/isolation
