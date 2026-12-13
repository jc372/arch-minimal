#!/bin/bash
# Builds the graphical installer (gui/) into build/packages/, for the live system.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
out=$here/build/packages
mkdir -p "$out"
rm -f "$out"/arch-minimal-installer-*.pkg.tar.*
(cd "$here/gui/packaging" && PKGDEST="$out" PKGEXT=.pkg.tar.zst makepkg -f --cleanbuild --nodeps >&2)   # the fonts are needed in the live system, not here
rm -rf "$here/gui/packaging/src" "$here/gui/packaging/pkg"
ls "$out"/arch-minimal-installer-*.pkg.tar.zst
