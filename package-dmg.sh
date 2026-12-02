#!/bin/bash
# Usage: bash package-dmg.sh [output-directory]
# Packages the existing signed app; does not rebuild or modify it.
set -euo pipefail
cd "$(dirname "$0")"
bundle="$PWD/NMR Studio.app"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bundle/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$bundle/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "Invalid bundle version" >&2; exit 1; }
output_dir="${1:-$PWD/.build/release-$version}"
mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
image_name="NMR-Studio-$version-macOS-arm64.dmg"
image="$output_dir/$image_name"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/nmrstudio-dmg.XXXXXX")
mounted=false
cleanup() {
    if [[ "$mounted" == true ]]; then
        if ! hdiutil detach "$scratch/mount" >/dev/null; then
            echo "Could not detach validation volume: $scratch/mount" >&2
            return 1
        fi
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
mkdir "$scratch/staging" "$scratch/mount"
codesign --verify --deep --strict "$bundle"
ditto "$bundle" "$scratch/staging/NMR Studio.app"
ln -s /Applications "$scratch/staging/Applications"
hdiutil create -srcfolder "$scratch/staging" -volname "NMR Studio $version" \
    -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$image"
hdiutil verify "$image"
hdiutil attach "$image" -readonly -nobrowse -mountpoint "$scratch/mount" >/dev/null
mounted=true
installed="$scratch/mount/NMR Studio.app"
[[ "$(readlink "$scratch/mount/Applications")" == /Applications ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$installed/Contents/Info.plist")" == "$version" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$installed/Contents/Info.plist")" == "$build" ]]
codesign --verify --deep --strict "$installed"
diff -qr "$bundle" "$installed"
hdiutil detach "$scratch/mount" >/dev/null
mounted=false
(cd "$output_dir" && shasum -a 256 "$image_name" > "$image_name.sha256")
printf 'Verified NMR Studio %s (build %s): %s\n' "$version" "$build" "$image"
