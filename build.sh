#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
upstream="$root/Upstream"
build="$root/Build"
app="$build/RestoreToiPhone.app"
mkdir -p "$upstream" "$build/binaries" "$build/ModuleCache"

asset() {
    local url="$1" path="$2" digest="$3"
    if [[ ! -f "$path" ]]; then
        curl --fail --location --silent --show-error --retry 2 -o "$path.partial" "$url"
        mv "$path.partial" "$path"
    fi
    local actual
    actual="$(shasum -a 256 "$path" | cut -d ' ' -f 1)"
    if [[ "$actual" != "$digest" ]]; then
        echo "Checksum does not match: $path" >&2
        exit 1
    fi
}

for pair in arm64 amd64; do
    if [[ "$pair" == arm64 ]]; then
        expected=3ad673375ea6bc479df0340df03950c3f6669ab554466b05e4bb99b3369d0dd2
    else
        expected=8d1d93c1f72724cec01e72dab30ecb8eb3faf4c783f71d2310c2db3c7976efbb
    fi
    name="ipatool-2.8.1-macos-$pair"
    archive="$upstream/$name.tar.gz"
    asset "https://github.com/majd/ipatool/releases/download/v2.8.1/$name.tar.gz" "$archive" "$expected"
    tar -xOzf "$archive" "bin/$name" > "$build/binaries/ipatool-$pair"
done

asset "https://github.com/danielpaulus/go-ios/releases/download/v1.3.2/go-ios-mac.zip" \
    "$upstream/go-ios-mac.zip" 100f225bfdd039081bcbdaf45029df3e67032673f3e0ca1fa3c050898c230c57

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "$build/binaries/ipatool-arm64" "$build/binaries/ipatool-amd64" \
    -output "$app/Contents/MacOS/ipatool"
unzip -p "$upstream/go-ios-mac.zip" ios > "$app/Contents/MacOS/ios"
chmod 755 "$app/Contents/MacOS/ipatool" "$app/Contents/MacOS/ios"
cp "$root/"*-LICENSE.txt "$app/Contents/Resources/"
if [[ -d "$root/Resources" ]]; then ditto "$root/Resources" "$app/Contents/Resources"; fi
cp "$root/Info.plist" "$app/Contents/Info.plist"

sdk="$(xcrun --show-sdk-path)"
for architecture in arm64 x86_64; do
    swiftc -O -swift-version 5 -sdk "$sdk" -target "$architecture-apple-macosx14.0" \
        -module-cache-path "$build/ModuleCache" -module-name RestoreToiPhone \
        "$root/Sources/"*.swift -o "$build/binaries/RestoreToiPhone-$architecture"
done
lipo -create "$build/binaries/RestoreToiPhone-arm64" "$build/binaries/RestoreToiPhone-x86_64" \
    -output "$app/Contents/MacOS/RestoreToiPhone"

mkdir -p "$build/AppIcon.iconset"
swift -module-cache-path "$build/ModuleCache" "$root/MakeIcon.swift" "$build/icon.png"
for size in 16 32 128 256 512; do
    stem="$(printf 'icon_%sx%s' "$size" "$size")"
    sips -z "$size" "$size" "$build/icon.png" --out "$build/AppIcon.iconset/$stem.png" >/dev/null
    pixels="$((size * 2))"
    sips -z "$pixels" "$pixels" "$build/icon.png" --out "$build/AppIcon.iconset/$stem@2x.png" >/dev/null
done
iconutil -c icns "$build/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"

codesign --force --timestamp=none --sign - "$app/Contents/MacOS/ios"
codesign --force --timestamp=none --sign - "$app/Contents/MacOS/ipatool"
codesign --force --timestamp=none --sign - "$app"
codesign --verify --deep --strict "$app"
printf 'Built %s\n' "$app"

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf 'Invalid app version: %s\n' "$version" >&2
    exit 1
fi

stage="$(mktemp -d "$build/dmg.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/content"
ditto "$app" "$stage/content/RestoreToiPhone.app"
ln -s /Applications "$stage/content/Applications"
cp "$root/README.md" "$stage/content/"
if [[ -f "$root/LICENSE" ]]; then cp "$root/LICENSE" "$stage/content/"; fi

dmg="$build/RestoreToiPhone-$version-macOS.dmg"
hdiutil create -quiet -fs HFS+ -format UDZO -volname RestoreToiPhone \
    -srcfolder "$stage/content" "$stage/package.dmg"
hdiutil verify -quiet "$stage/package.dmg"
mv -f "$stage/package.dmg" "$dmg"
printf 'Built %s\n' "$dmg"
