#!/bin/bash
# Builds the Apps & Helpers package (github.com/jc372/arch-apps) into build/packages/, for the stick: the installer
# puts it in the new system, and it opens once at the first login. ARCH_APPS_SRC names the checkout (default: the
# arch-apps folder next to this repo). Once its releases are public, the image can download the release instead.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
src=${ARCH_APPS_SRC:-$here/../arch-apps}
[[ -f $src/packaging/PKGBUILD ]] || { echo "build-arch-apps: no arch-apps checkout at $src" >&2; exit 1; }
out=$here/build/packages
mkdir -p "$out"
rm -f "$out"/arch-apps-*.pkg.tar.*
(cd "$src/packaging" && PKGDEST="$out" PKGEXT=.pkg.tar.zst makepkg -f --cleanbuild >&2)
ls "$out"/arch-apps-*.pkg.tar.zst
