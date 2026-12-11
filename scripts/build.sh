#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

# Keep compiler caches inside this project for reproducible local builds.
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
swift build -c release
bin_path="$(swift build -c release --show-bin-path)"
app_name="Korean Filename Fix"
app_path="$PWD/dist/$app_name.app"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$bin_path/KoreanFilenameFix" "$app_path/Contents/MacOS/KoreanFilenameFix"
cp "$bin_path/kofix" "$PWD/dist/kofix"
cp Resources/Info.plist "$app_path/Contents/Info.plist"
cp Resources/AppIcon.icns "$app_path/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app_path"
touch "$app_path"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$PWD/dist/$app_name.zip"
printf '\nBuilt %s\nArchive: %s/dist/%s.zip\nCLI: %s/dist/kofix\n' "$app_path" "$PWD" "$app_name" "$PWD"
