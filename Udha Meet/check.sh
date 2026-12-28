#!/bin/bash
set -eu
cd "$(dirname "$0")"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -module-cache-path "$TMPDIR/udha-meet-swift-cache-$UID" BrowserTest.swift -o "$out/browser"
python3 -B test.py "$out/browser"
python3 -I -B install.py --check
python3 -B test_install.py
