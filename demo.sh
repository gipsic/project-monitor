#!/bin/bash
# Draws the images in docs with made-up data.
set -euo pipefail
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
swiftc -swift-version 5 -target arm64-apple-macosx14.0 -parse-as-library \
  $(ls Sources/*.swift | grep -v Main.swift) Tests/Demo.swift -o "$T/demo"
"$T/demo" docs -lang en
