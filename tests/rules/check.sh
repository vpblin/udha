#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
out=build/rules-tests
mkdir -p "$out"
store() {
    swiftc -module-cache-path "$PWD/$out/cache" Udha.AIDesktop/Brain/RulesStore.swift tests/rules/main.swift -o "$out/check"
    "$out/check"
}
editor() {
    # Only the text view, which is private to the pane.
    { echo 'import SwiftUI'; echo 'import AppKit'; sed -n '/^private struct PlainTextEditor/,$p' Udha.AIDesktop/Shell/RulesPane.swift | sed 's/^private //'; } > "$out/PlainTextEditor.swift"
    swiftc -parse-as-library -module-cache-path "$PWD/$out/cache-editor" "$out/PlainTextEditor.swift" tests/rules/editor.swift -o "$out/editor"
    "$out/editor"
}
store & a=$!
editor & b=$!
status=0
wait $a || status=1
wait $b || status=1
exit $status
