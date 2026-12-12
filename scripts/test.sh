#!/usr/bin/env bash
# Roda a suite. Sem Xcode (so Command Line Tools), o `swift test` puro nao acha o modulo
# Testing nem a lib_TestingInterop: aponta os caminhos do CLT. Argumentos extras vao pro
# `swift test` (ex. --filter ProvidersDez).
set -euo pipefail
cd "$(dirname "$0")/.."
CLT=/Library/Developer/CommandLineTools/Library/Developer
EXTRA=()
if [[ "$(xcode-select -p 2>/dev/null)" == /Library/Developer/CommandLineTools* && -d "$CLT/Frameworks/Testing.framework" ]]; then
  EXTRA=(-Xswiftc -F -Xswiftc "$CLT/Frameworks"
         -Xlinker -F -Xlinker "$CLT/Frameworks"
         -Xlinker -rpath -Xlinker "$CLT/Frameworks"
         -Xlinker -rpath -Xlinker "$CLT/usr/lib")
fi
exec swift test "${EXTRA[@]}" "$@"
