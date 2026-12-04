#!/bin/bash
# Local development packaging.
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
configuration="release"

if [ "${1:-}" = "--debug" ]; then
  configuration="debug"
  shift
fi
if [ "$#" -ne 0 ]; then
  echo "Usage: $0 [--debug]" >&2
  exit 2
fi

cd "$project_dir"
swift build --configuration "$configuration" --product Nooklet
swift build --configuration "$configuration" --product NookletFinderExtension
bin_dir="$(swift build --configuration "$configuration" --show-bin-path)"
output_dir="$project_dir/.build/app"
mkdir -p "$output_dir"
staging_dir="$(mktemp -d "$output_dir/.package.XXXXXX")"
trap 'rm -rf "$staging_dir"' EXIT
staging_app="$staging_dir/Nooklet.app"
mkdir -p "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources"

cp "$project_dir/Resources/Info.plist" "$staging_app/Contents/Info.plist"
cp "$project_dir/LICENSE" "$staging_app/Contents/Resources/LICENSE"
cp "$bin_dir/Nooklet" "$staging_app/Contents/MacOS/Nooklet"
chmod 755 "$staging_app/Contents/MacOS/Nooklet"
media_source="$project_dir/Vendor/MediaRemoteAdapter"
media_framework="$staging_app/Contents/Frameworks/MediaRemoteAdapter.framework"
mkdir -p "$media_framework/Versions/A/Resources" "$staging_app/Contents/Resources/MediaRemoteAdapter"
media_archs=()
for architecture in $(/usr/bin/lipo -archs "$bin_dir/Nooklet"); do
  media_archs+=(-arch "$architecture")
done
minimum_os="$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$staging_app/Contents/Info.plist")"
/usr/bin/xcrun clang "${media_archs[@]}" -dynamiclib -fobjc-arc -O2 -mmacosx-version-min="$minimum_os" \
  -I "$media_source/src" -I "$media_source/include" -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
  -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter \
  "$media_source"/src/{adapter,private,utility}/*.m -o "$media_framework/Versions/A/MediaRemoteAdapter"
media_info="$media_framework/Versions/A/Resources/Info.plist"
/usr/bin/plutil -create xml1 "$media_info"
/usr/bin/plutil -insert CFBundleIdentifier -string dev.nooklet.MediaRemoteAdapter "$media_info"
/usr/bin/plutil -insert CFBundlePackageType -string FMWK "$media_info"
/usr/bin/plutil -insert CFBundleExecutable -string MediaRemoteAdapter "$media_info"
ln -s A "$media_framework/Versions/Current"
ln -s Versions/Current/MediaRemoteAdapter "$media_framework/MediaRemoteAdapter"
ln -s Versions/Current/Resources "$media_framework/Resources"
cp "$media_source/mediaremote-adapter.pl" "$media_source/LICENSE" "$staging_app/Contents/Resources/MediaRemoteAdapter/"
finder_extension="$staging_app/Contents/PlugIns/NookletFinderExtension.appex"
mkdir -p "$finder_extension/Contents/MacOS"
cp "$project_dir/Resources/FinderExtension-Info.plist" "$finder_extension/Contents/Info.plist"
cp "$bin_dir/NookletFinderExtension" "$finder_extension/Contents/MacOS/NookletFinderExtension"
for key in CFBundleShortVersionString CFBundleVersion LSMinimumSystemVersion; do
  value="$(/usr/bin/plutil -extract "$key" raw "$staging_app/Contents/Info.plist")"
  /usr/bin/plutil -insert "$key" -string "$value" "$finder_extension/Contents/Info.plist"
done
swift "$project_dir/scripts/draw-icon.swift" "$staging_dir/Nooklet.iconset" \
  "$staging_app/Contents/Resources/NookletMenuBar.png"
/usr/bin/iconutil --convert icns --output "$staging_app/Contents/Resources/Nooklet.icns" \
  "$staging_dir/Nooklet.iconset"

# The executable resolves packaged resources from Contents/Resources first;
# Bundle.module remains the fallback when launched directly by SwiftPM.
for resource_bundle in "$bin_dir"/*.bundle; do
  [ -d "$resource_bundle" ] || continue
  /usr/bin/ditto "$resource_bundle" "$staging_app/Contents/Resources/$(basename "$resource_bundle")"
done

/usr/bin/plutil -lint "$staging_app/Contents/Info.plist"
/usr/bin/plutil -lint "$finder_extension/Contents/Info.plist" "$project_dir/Resources/FinderExtension.entitlements" \
  "$project_dir/Resources/Nooklet.entitlements"
"$project_dir/scripts/sign-app.sh" "$staging_app" "$staging_dir" "$finder_extension" \
  "$project_dir/Resources/FinderExtension.entitlements" "$project_dir/Resources/Nooklet.entitlements"
/usr/bin/codesign --verify --deep --strict "$staging_app"

# Replace only this script's generated application, after packaging succeeds.
destination="$output_dir/Nooklet.app"
if [ -e "$destination" ]; then
  rm -rf "$destination"
fi
mv "$staging_app" "$destination"
printf 'Built %s\n' "$destination"
printf 'Open with: open "%s"\n' "$destination"
