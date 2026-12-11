#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

# Keep compiler caches inside this project for reproducible local builds.
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
swift build -c release
bin_path="$(swift build -c release --show-bin-path)"
app_path="$PWD/dist/NFD2NFC.app"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$bin_path/NFCApp" "$app_path/Contents/MacOS/NFCApp"
cp "$bin_path/nfd2nfc" "$PWD/dist/nfd2nfc"
cp Resources/Info.plist "$app_path/Contents/Info.plist"
cp Resources/AppIcon.icns "$app_path/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app_path"
touch "$app_path"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$PWD/dist/NFD2NFC.zip"
printf '\nBuilt %s\nArchive: %s/dist/NFD2NFC.zip\nCLI: %s/dist/nfd2nfc\n' "$app_path" "$PWD" "$PWD"
