#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

app="Video References.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/module-cache
swiftc -swift-version 6 -target "$(uname -m)-apple-macosx14.0" -module-cache-path .build/module-cache \
    VideoReferences.swift ReferenceDownload.swift ProcessRunner.swift -o "$app/Contents/MacOS/VideoReferences"
cp Info.plist "$app/Contents/Info.plist"
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf 'Built %s\n' "$app"
