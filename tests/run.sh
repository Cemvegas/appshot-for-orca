#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
sed '/CLI entry point/,$d' native/Pencere.swift > "$temp/main.swift"
if [[ "${1:-}" == "--retry" ]]; then
  cat tests/sessions.swift tests/retry.swift >> "$temp/main.swift"
else
  cat tests/window-test.swift >> "$temp/main.swift"
fi
swiftc -swift-version 5 "$temp/main.swift" -o "$temp/PencereQA"
"$temp/PencereQA" "$@"
