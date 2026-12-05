#!/usr/bin/env bash
# Wrap a built PyriteIDE.app into a drag-to-install DMG.
#
#   packaging/macos/make_dmg.sh <app-bundle> <output-dir> <version>
#
# Produces <output-dir>/PyriteIDE-<version>-macos-<arch>.dmg, where <arch> is
# derived from the bundle's own Mach-O slices (universal / arm64 / x64) rather
# than from the build host, so the file name cannot lie about what is inside.
# The image holds the app plus the usual /Applications symlink; there is no
# custom window layout because the CI runner has no GUI session to lay one out.

set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 <app-bundle> <output-dir> <version>" >&2
  exit 2
fi

app=$1
out_dir=$2
version=$3

if [[ ! -d $app ]]; then
  echo "error: app bundle not found: $app" >&2
  exit 1
fi

app_name=$(basename "$app")
binary="$app/Contents/MacOS/${app_name%.app}"

# `lipo -archs` prints e.g. "x86_64 arm64"; fall back to the host arch if the
# binary cannot be inspected so the build still yields a usable image.
archs=$(lipo -archs "$binary" 2>/dev/null || true)
case "$archs" in
  *arm64*) if [[ $archs == *x86_64* ]]; then label=universal; else label=arm64; fi ;;
  *x86_64*) label=x64 ;;
  *) label=$(uname -m) ;;
esac

staging=$(mktemp -d "${TMPDIR:-/tmp}/pyriteide-dmg.XXXXXX")
cleanup() { rm -rf "$staging"; }
trap cleanup EXIT

ditto "$app" "$staging/$app_name"
ln -s /Applications "$staging/Applications"

mkdir -p "$out_dir"
dmg="$out_dir/PyriteIDE-${version}-macos-${label}.dmg"
rm -f "$dmg"

# UDZO keeps the image compact; HFS+ stays readable on every macOS version the
# app supports, unlike APFS images created on macOS 14+.
hdiutil create \
  -volname PyriteIDE \
  -srcfolder "$staging" \
  -fs HFS+ \
  -format UDZO \
  -ov \
  -quiet \
  "$dmg"

echo "created $dmg"
