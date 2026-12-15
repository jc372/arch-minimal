#!/bin/bash
# Builds the Jigs package (github.com/thinhammer/jigs) into build/packages/, for the stick: the installer
# puts it in the new system, and it opens once at the first login. JIGS_SRC names the checkout (ARCH_APPS_SRC is also accepted; by default, use the
# jigs folder next to this repo, falling back to arch-apps). Once its releases are public, the image can download the release instead.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
default_src=$here/../jigs
[[ -d $default_src ]] || default_src=$here/../arch-apps
src=${JIGS_SRC:-${ARCH_APPS_SRC:-$default_src}}
[[ -f $src/packaging/PKGBUILD ]] || { echo "build-jigs: no jigs checkout at $src" >&2; exit 1; }
out=$here/build/packages
mkdir -p "$out"
rm -f "$out"/jigs-*.pkg.tar.*
(cd "$src/packaging" && PKGDEST="$out" PKGEXT=.pkg.tar.zst makepkg -f --cleanbuild >&2)
ls "$out"/jigs-*.pkg.tar.zst
