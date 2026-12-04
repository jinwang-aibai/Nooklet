#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
swift build -c debug --product Nooklet
bin_dir="$(swift build -c debug --show-bin-path)"
temporary="$(mktemp -d)"
trap 'rm -f "$temporary/check"; rmdir "$temporary"' EXIT
swiftc -parse-as-library -package-name nooklet -I "$bin_dir/Modules" -I "$bin_dir/NookletMenuBarBridge.build" \
  Tests/NookletInteractionTests/*.swift "@$bin_dir/Nooklet.product/Objects.LinkFileList" -o "$temporary/check"
"$temporary/check" --recording-menu
"$temporary/check" --clipboard-input
"$temporary/check"
if [[ " $* " == *" --record-fixture "* ]]; then "$temporary/check" --record-fixture; fi
