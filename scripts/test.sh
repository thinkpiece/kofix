#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

# Some Command Line Tools releases ship Testing's macro library but do not
# discover it automatically. Specify it when present; no Xcode app is needed.
compiler_path="$(xcrun --find swiftc)"
compiler_usr="$(dirname "$(dirname "$compiler_path")")"
testing_plugin="$compiler_usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
testing_flags=()
if [[ -f "$testing_plugin" ]]; then
    testing_flags=(-Xswiftc -load-plugin-library -Xswiftc "$testing_plugin")
fi
swift test --disable-xctest "${testing_flags[@]}" "$@"
