#!/bin/zsh
# Pictures of the widget and the settings window in every state. Usage: tools/shots/run.sh [folder] [--film]
set -e
cd "$(dirname "$0")/../.."
mkdir -p build
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14" $(ls Sources/*.swift | grep -v main.swift) tools/shots/main.swift -o build/shots-tool 2>&1 | grep -v "warning:" || true
build/shots-tool "${1:-build/shots}" "${@:2}"
