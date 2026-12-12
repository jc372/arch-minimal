#!/bin/bash
# Copies this checkout's installer files into the newest live image's /root/arch-minimal, without rebuilding it or
# needing root: the live partition is taken out, changed with debugfs, and put back.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
image=$(ls "$here"/build/arch-minimal-*.img | sort | tail -1)
read -r start sectors < <(sfdisk --dump "$image" | sed -n 's/.*start= *\([0-9]*\), size= *\([0-9]*\),.*name="ARCHMIN_LIVE".*/\1 \2/p')
part=$here/build/live-part.img
dd if="$image" of="$part" bs=512 skip="$start" count="$sectors" conv=sparse status=none
commands=$(mktemp)
(cd "$here" && git ls-files -co --exclude-standard | grep -v '^build/') | while read -r file; do
  dir=$(dirname "/root/arch-minimal/$file")
  echo "mkdir $dir"
  echo "rm /root/arch-minimal/$file"
  echo "write $here/$file /root/arch-minimal/$file"
  echo "sif /root/arch-minimal/$file uid 0"
  echo "sif /root/arch-minimal/$file gid 0"
done >"$commands"
# The Apps & Helpers package, as build-image.sh puts it on the stick.
"$here/tools/build-arch-apps.sh" >/dev/null 2>"$here/build/arch-apps-build.log"
{
  echo "mkdir /root/arch-minimal/packages"
  for old in $(debugfs -R "ls -p /root/arch-minimal/packages" "$part" 2>/dev/null | awk -F/ '$6 ~ /pkg.tar/ {print $6}'); do
    echo "rm /root/arch-minimal/packages/$old"
  done
  for file in "$here"/build/packages/arch-apps-*.pkg.tar.zst; do
    echo "write $file /root/arch-minimal/packages/$(basename "$file")"
    echo "sif /root/arch-minimal/packages/$(basename "$file") uid 0"
    echo "sif /root/arch-minimal/packages/$(basename "$file") gid 0"
  done
} >>"$commands"
debugfs -w -f "$commands" "$part" >/dev/null 2>&1 || true
debugfs -R "cat /root/arch-minimal/install.sh" "$part" 2>/dev/null | cmp -s - "$here/install.sh" || { echo "update-image: install.sh didn't go in" >&2; exit 1; }
dd if="$part" of="$image" bs=512 seek="$start" conv=notrunc,sparse status=none
rm -f "$part" "$commands"
echo "updated $(basename "$image")"
