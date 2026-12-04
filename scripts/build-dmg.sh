#!/bin/bash
set -euo pipefail

developer_id=false
if [ "${1:-}" = "--developer-id" ]; then
  developer_id=true
  shift
fi
if [ "$#" -gt 1 ] || [[ "${1:-}" == --* ]]; then
  printf 'Usage: %s [--developer-id] [output-directory]\n' "$0" >&2
  exit 2
fi

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
output_dir="$project_dir/.build/distribution"
if "$developer_id"; then output_dir="$output_dir/developer-id"; fi
if [ "$#" -eq 1 ]; then output_dir="$1"; fi

if "$developer_id"; then
  # Use an unambiguous identity with a private key. Verify its actual certificate
  # and the staged binaries after signing, independent of the common name.
  identity="$(/usr/bin/security find-identity -v -p codesigning |
    /usr/bin/awk -F '"' -v selected="${NOOKLET_SIGNING_IDENTITY:-}" '
      $2 ~ /^Developer ID Application: / {
        hash = $1
        sub(/^.*\)[[:space:]]+/, "", hash)
        sub(/[[:space:]]+$/, "", hash)
        if (length(hash) == 40 && hash ~ /^[[:xdigit:]]+$/ &&
            (selected == "" || selected == $2 || toupper(selected) == toupper(hash))) print toupper(hash)
      }' | /usr/bin/sort -u)"
  case "$identity" in
    '') echo 'No matching Developer ID Application signing identity with a private key on this build Mac.' >&2; exit 1 ;;
    *$'\n'*) echo 'Multiple Developer ID Application identities match. Set NOOKLET_SIGNING_IDENTITY to the intended certificate fingerprint.' >&2; exit 1 ;;
  esac
fi

mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"

if "$developer_id"; then
  NOOKLET_DEVELOPER_ID_SHA1="$identity" "$project_dir/scripts/build-app.sh"
else
  "$project_dir/scripts/build-app.sh"
fi

staging="$(mktemp -d "$project_dir/.build/dmg.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/volume"
app="$staging/volume/Nooklet.app"
/usr/bin/ditto "$project_dir/.build/app/Nooklet.app" "$app"
if "$developer_id"; then
  signing_requirement="anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf = H\"$identity\""
  /usr/bin/codesign --verify --deep --strict "$app"
  /usr/bin/codesign --verify --strict -R="identifier \"dev.local.Nooklet\" and $signing_requirement" "$app"
fi

version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
if beta="$(/usr/bin/plutil -extract NookletBetaNumber raw "$app/Contents/Info.plist" 2>/dev/null)"; then
  version="$version-beta.$beta"
fi
architectures="$(/usr/bin/lipo -archs "$app/Contents/MacOS/Nooklet" | tr ' ' '-')"
filename="Nooklet-$version-$architectures.dmg"

ln -s /Applications "$staging/volume/Applications"

/usr/bin/hdiutil create -quiet -volname Nooklet -fs HFS+ -format UDZO \
  -srcfolder "$staging/volume" "$staging/$filename"
if "$developer_id"; then
  /usr/bin/codesign --timestamp --sign "$identity" "$staging/$filename"
  /usr/bin/codesign --verify --strict -R="$signing_requirement" "$staging/$filename"
fi
/usr/bin/hdiutil verify "$staging/$filename"
mv "$staging/$filename" "$output_dir/$filename"
printf 'Built %s\n' "$output_dir/$filename"
