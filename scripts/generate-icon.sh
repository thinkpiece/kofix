#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ModuleCache
swift -module-cache-path .build/ModuleCache scripts/generate-icon.swift
iconutil --convert icns Resources/AppIcon.iconset --output Resources/AppIcon.icns
printf 'Generated Resources/AppIcon.icns\n'
