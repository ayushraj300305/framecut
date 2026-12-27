#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
source_dir="$project_dir/src"
app_path="${1:-$project_dir/build/Framecut.app}"

mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
xcrun clang -fobjc-arc -O2 -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations \
    -mmacosx-version-min=13.0 -Wl,-rpath,/Applications/IINA.app/Contents/Frameworks \
    -framework Cocoa -framework QuartzCore -framework OpenGL \
    -framework AVKit -framework AVFoundation -framework CoreMedia -framework CoreVideo \
    "$source_dir/main.m" "$source_dir/Media.m" "$source_dir/NativePicture.m" -o "$app_path/Contents/MacOS/Framecut"

cp "$source_dir/Info.plist" "$app_path/Contents/"
cp "$source_dir/Framecut.icns" "$source_dir/WelcomeBridge.jpg" \
    "$app_path/Contents/Resources/"
cp "$project_dir/LICENSE" "$project_dir/THIRD-PARTY.md" "$app_path/Contents/Resources/"
codesign --force --sign - "$app_path"
codesign --verify --strict "$app_path"
