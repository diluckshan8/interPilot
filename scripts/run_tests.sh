#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

cd "$ROOT_DIR"
swift test \
  --enable-swift-testing \
  --disable-xctest \
  -Xswiftc -F -Xswiftc "$CLT_FRAMEWORKS"
