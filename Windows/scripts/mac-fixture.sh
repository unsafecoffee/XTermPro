#!/bin/bash
# Run from Windows/ after swift build -c debug in the project root.
set -euo pipefail
module="$(cd ../.build/debug && pwd -P)"
output="$PWD/out/mac-fixture"
mkdir -p "$output"
xcrun swiftc -target "$(uname -m)-apple-macosx14.0" -swift-version 5 \
  -I "$module/Modules" -I "$module/Bridge.build" -F "$module" \
  -Xlinker -rpath -Xlinker "$module" -lcurl \
  tests/mac-fixture.swift "$module"/Bridge.build/*.o "$module"/SwiftTerm.build/*.o \
  "$module"/XTermPro.build/*.o -o "$output/writer"
"$output/writer" "$output"
