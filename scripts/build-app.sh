#!/bin/bash
# Builds Overnight.app.
#
#   scripts/build-app.sh [--universal] [--out DIR]
#
# --universal builds for Apple silicon and Intel instead of just this Mac.
# The app goes in DIR, build/ by default. It's ad-hoc signed unless
# SIGN_IDENTITY names a certificate, such as "Developer ID Application".

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out=$root/build
archs=("$(uname -m)")
while [ $# -gt 0 ]; do
  case $1 in
    --universal) archs=(arm64 x86_64) ;;
    --out) out=${2:?--out needs a folder}; shift ;;
    *) echo "usage: scripts/build-app.sh [--universal] [--out DIR]" >&2; exit 2 ;;
  esac
  shift
done
mkdir -p "$out"
out=$(cd "$out" && pwd)
app=$out/Overnight.app
cd "$root"
version=$(cat VERSION)

# swiftc doesn't tell the linker which SDK it builds with, and AppKit gives a
# program without one the look and behavior of the oldest macOS it supports.
sdk=$(xcrun --sdk macosx --show-sdk-path)
sdk_version=$(xcrun --sdk macosx --show-sdk-version)

# One build per architecture, side by side.
swift_build() {
  xcrun swift build -c release --arch "$1" --scratch-path ".build/app-$1" \
    -Xswiftc -Osize -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$sdk" -Xcc -Os -Xlinker -dead_strip -Xlinker -dead_strip_dylibs "${@:2}"
}
pids=()
for arch in "${archs[@]}"; do
  swift_build "$arch" >&2 &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done
bins=()
for arch in "${archs[@]}"; do bins+=("$(swift_build "$arch" --show-bin-path)"); done

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp Resources/AppIcon.icns Resources/Menu*.png "$app/Contents/Resources/"
plist=$app/Contents/Info.plist
cp Resources/Info.plist "$plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert CFBundleVersion -string "$version" "$plist"
plutil -convert binary1 "$plist"

sign=(codesign --force --sign "${SIGN_IDENTITY:--}")
# Notarization needs the hardened runtime and a timestamp.
if [ "${SIGN_IDENTITY:--}" != - ]; then sign+=(--options runtime --timestamp); fi

# Copies a program into the app, without the symbols nothing looks up.
install_binary() {
  local name=$1 to=$app/Contents/$2/$1
  lipo -create "${bins[@]/%//$name}" -output "$to"
  codesign --remove-signature "$to"
  strip -rSTx "$to"
}
install_binary overnight MacOS
linked=$(vtool -show-build "$app/Contents/MacOS/overnight" | awk '$1 == "sdk" {print $2}' | sort -u)
if [ "$linked" != "$sdk_version" ]; then
  echo "overnight isn't linked against the macOS $sdk_version SDK" >&2
  exit 1
fi
for name in overnight-hook overnight-helper; do
  install_binary "$name" Helpers
  "${sign[@]}" --identifier "dev.local.overnight.${name#overnight-}" "$app/Contents/Helpers/$name"
done
# Last, since it seals everything above.
"${sign[@]}" "$app"
codesign --verify --deep --strict "$app"

echo "$app $version ($(lipo -archs "$app/Contents/MacOS/overnight")), $(du -sk "$app" | cut -f1) KB"
