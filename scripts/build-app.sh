#!/bin/bash
# Cria dist/Mescla.app. Com --universal, compila para Apple Silicon e Intel.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(-c release)
[[ "${1:-}" == "--universal" ]] && flags+=(--arch arm64 --arch x86_64)
swift build "${flags[@]}" --product Mescla
bin="$(swift build "${flags[@]}" --show-bin-path)"
app=dist/Mescla.app
rm -rf "$app" dist/Mescla.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" dist/Mescla.iconset
cp "$bin/Mescla" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/icon.png --out "dist/Mescla.iconset/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Resources/icon.png --out "dist/Mescla.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns dist/Mescla.iconset -o "$app/Contents/Resources/Mescla.icns"
rm -rf dist/Mescla.iconset
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Pronto: $app"
