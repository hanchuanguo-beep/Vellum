#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
swiftc -parse-as-library LexoraApp.swift -o build/Lexora -framework SwiftUI -framework AppKit
printf 'Built %s\n' "$PWD/build/Lexora"
