#!/bin/bash
# Mirror the open-licensed Omarchy packages bootaarch needs to object storage (Cloudflare R2 via rclone).
#
#   tools/mirror-omarchy.sh [--channel stable|rc] [--dest r2:thinhammer-mirror]
#                           [--prefix omarchy] [--packages "pkg ..."] [--dry-run]
#
# Only packages whose declared license is not a LicenseRef (proprietary/third-party terms) are mirrored; anything
# else is refused. The default set is what the live ISO takes from Omarchy and is openly licensed:
#   linux-omarchy (GPL-2.0-only), linux-omarchy-dtbs (GPL-2.0-only), systemd-stub-omarchy (LGPL-2.1-or-later),
#   omarchy-keyring (GPL-3.0-or-later)
# Per-laptop *-firmware packages are NOT mirrored: their metadata is LicenseRef-proprietary and Omarchy extracts
# them from OEM Windows driver downloads (see docs/compliance.md); they need per-package redistribution approval.
#
# What is published under $DEST/$PREFIX/$CHANNEL/$ARCH/:
#   <package files> and their .sig files, unmodified (signed by Omarchy's key, verified with Omarchy's keyring)
#   omarchy.db + omarchy.db.tar.gz   a filtered pacman database holding only the mirrored packages (unsigned; clients
#                                    should use SigLevel = Required DatabaseOptional, package signatures stay checked)
#   SHA256SUMS, PROVENANCE.txt, SOURCES.txt, MIRROR-README.txt
#
# The upstream repository is read, not modified. Corresponding-source references (recipe commit and upstream source
# URLs) are written to SOURCES.txt; publish the source archives alongside before offering these binaries as a
# complete GPL distribution.
set -euo pipefail

die() { printf 'mirror-omarchy.sh: %s\n' "$*" >&2; exit 1; }
say() { printf '%s\n' "$*"; }

CHANNEL=stable ARCH=aarch64 UPSTREAM=https://pkgs.omarchy.org
DEST=${R2_REMOTE:-r2:thinhammer-mirror}
PREFIX=${MIRROR_PREFIX:-omarchy}
DRY=no
PACKAGES=(linux-omarchy linux-omarchy-dtbs systemd-stub-omarchy omarchy-keyring)
RECIPES_REPO=https://github.com/omacom/omarchy-pkgs

while (( $# )); do
  case $1 in
    --channel) CHANNEL=${2:?}; shift ;;
    --dest) DEST=${2:?}; shift ;;
    --prefix) PREFIX=${2:?}; shift ;;
    --packages) read -r -a PACKAGES <<<"${2:?}"; shift ;;
    --dry-run) DRY=yes ;;
    -h|--help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done
[[ $CHANNEL == stable || $CHANNEL == rc ]] || die "channel must be stable or rc"
for tool in curl zstd tar sha256sum gpgv; do command -v "$tool" >/dev/null || die "$tool is missing"; done
command -v bsdtar >/dev/null || tar --zstd --help >/dev/null 2>&1 || die "need bsdtar or tar with zstd support"
pkginfo() { if command -v bsdtar >/dev/null; then bsdtar -xOf "$1" .PKGINFO; else tar --zstd -xOf "$1" .PKGINFO; fi; }

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
base=$UPSTREAM/$CHANNEL/$ARCH
say "Fetching $base/omarchy.db"
curl -fsSL --retry 3 -o "$work/omarchy.db" "$base/omarchy.db"
zstd -q -d -f "$work/omarchy.db" -o "$work/omarchy.db.tar"
mkdir "$work/db" "$work/out" "$work/newdb"
tar -xf "$work/omarchy.db.tar" -C "$work/db"

commit=${OMARCHY_PKGS_COMMIT:-$(git ls-remote "$RECIPES_REPO" refs/heads/master | cut -f1)}
[[ -n $commit ]] || commit=unknown
signal_key=""
if curl -fsSL --retry 3 -o "$work/omarchy.asc" \
    "https://raw.githubusercontent.com/omacom/omarchy-pkgs/$commit/pkgbuilds/omarchy-keyring/omarchy.gpg" &&
   gpg --dearmor -o "$work/omarchy.gpg" "$work/omarchy.asc" 2>/dev/null; then
  signal_key=$work/omarchy.gpg
else
  say "  warning: could not fetch Omarchy's keyring; package signatures will only be checked against SHA256SUMS"
fi

say "Selecting open-licensed packages: ${PACKAGES[*]}"
declare -A chosen=()
rows=()
for pkg in "${PACKAGES[@]}"; do
  dir=""
  # Find the package's desc in the upstream database by %NAME%.
  for d in "$work"/db/*/desc; do
    [[ -f $d ]] || continue
    n=$(awk '/^%NAME%$/{getline; print; exit}' "$d")
    if [[ $n == "$pkg" ]]; then dir=${d%/desc}; break; fi
  done
  [[ -n $dir ]] || die "package not found in $base/omarchy.db: $pkg"
  fname=$(awk '/^%FILENAME%$/{getline; print; exit}' "$dir/desc")
  ver=$(awk '/^%VERSION%$/{getline; print; exit}' "$dir/desc")
  sha=$(awk '/^%SHA256SUM%$/{getline; print; exit}' "$dir/desc")
  size=$(awk '/^%CSIZE%$/{getline; print; exit}' "$dir/desc")
  lic=$(awk '/^%LICENSE%$/{getline; print; exit}' "$dir/desc")
  # .PKGINFO carries the declared license; the db desc may omit it, so read it from the downloaded package below too.
  [[ -n $fname && -n $sha ]] || die "incomplete database entry for $pkg"
  say "  $pkg $ver ($size bytes)"
  curl -fsSL --retry 3 -o "$work/out/$fname" "$base/$fname"
  curl -fsSL --retry 3 -o "$work/out/$fname.sig" "$base/$fname.sig" || die "no signature for $fname"
  echo "$sha  $work/out/$fname" | sha256sum -c --quiet - || die "sha256 mismatch for $fname"
  [[ $(stat -c %s "$work/out/$fname") == "$size" ]] || die "size mismatch for $fname"
  if [[ -n $signal_key ]]; then
    gpgv --keyring "$signal_key" --quiet "$work/out/$fname.sig" "$work/out/$fname" ||
      die "PGP signature check failed for $fname"
  fi
  # The package's own .PKGINFO is authoritative: refuse LicenseRef-* (proprietary/third-party) packages.
  pkglic=$(pkginfo "$work/out/$fname" 2>/dev/null | sed -n 's/^license = //p' | paste -sd ',' - || true)
  if [[ -z $pkglic || $pkglic == *LicenseRef-* ]]; then
    say "  skipping $pkg: declared license '$pkglic' is not an open license"
    rm -f "$work/out/$fname" "$work/out/$fname.sig"
    continue
  fi
  cp -a "$dir" "$work/newdb/"
  chosen[$pkg]=$ver
  rows+=("$(printf '%s\t%s\t%s\t%s\t%s' "$pkg" "$ver" "$pkglic" "$fname" "$sha")")
done
(( ${#rows[@]} )) || die "no packages selected"

# Filtered pacman database for exactly the mirrored packages (same desc entries as upstream).
mapfile -t dbdirs < <(find "$work/newdb" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort)
tar -C "$work/newdb" -czf "$work/out/omarchy.db.tar.gz" "${dbdirs[@]}"
cp "$work/out/omarchy.db.tar.gz" "$work/out/omarchy.db"

# Verified recipe mappings and corresponding-source archives: binaries are only published together with the
# matching recipe archive (patches included) and any upstream source tarball, verified against the mapping.
recipe_file=${OMARCHY_RECIPES:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/compliance/omarchy-recipes.tsv}
[[ -f $recipe_file ]] || die "recipe mapping missing: $recipe_file"
say "Publishing corresponding source for each package"
git init -q --bare "$work/recipes"
git -C "$work/recipes" config core.autocrlf false
git -C "$work/recipes" remote add origin "$RECIPES_REPO"
mkdir -p "$work/out/sources"
declare -A source_lines=()
for row in "${rows[@]}"; do
  IFS=$'\t' read -r pkg ver lic fname sha <<<"$row"
  map=$(awk -F'\t' -v p="$pkg" -v a="$ARCH" -v v="$ver" '!/^#/ && $1==p && $2==a && $5==v' "$recipe_file")
  [[ -n $map ]] || die "no verified recipe mapping for $pkg $ver in $recipe_file"
  IFS=$'\t' read -r _ _ recipe_path recipe_commit _ upstream_url upstream_sha <<<"$map"
  say "  $pkg $ver <- pkgbuilds/$recipe_path@${recipe_commit:0:10}"
  src=$(curl -fsSL --retry 3 "https://raw.githubusercontent.com/omacom/omarchy-pkgs/$recipe_commit/pkgbuilds/$recipe_path/PKGBUILD") ||
    die "cannot fetch recipe $recipe_path@$recipe_commit"
  rv=$(sed -n 's/^pkgver=//p' <<<"$src" | tr -d "'\""); rr=$(sed -n 's/^pkgrel=//p' <<<"$src" | head -1 | tr -d "'\"")
  [[ -n $rv && "$rv-$rr" == "$ver" ]] ||
    die "recipe $recipe_path@$recipe_commit builds $rv-$rr, not $ver: refusing to publish mismatched source"
  outdir=$work/out/sources/$pkg/$ver
  mkdir -p "$outdir"
  git -C "$work/recipes" fetch -q --depth 1 origin "$recipe_commit" ||
    die "cannot fetch omarchy-pkgs commit $recipe_commit"
  git -C "$work/recipes" archive --format=tar.gz --prefix="recipe/" "$recipe_commit" "pkgbuilds/$recipe_path" \
    >"$outdir/recipe-$recipe_commit.tar.gz"
  published=("recipe-$recipe_commit.tar.gz")
  if [[ $upstream_url != - ]]; then
    upfile=$(basename "$upstream_url")
    curl -fsSL --retry 3 -o "$outdir/$upfile" "$upstream_url" || die "cannot fetch upstream source $upstream_url"
    echo "$upstream_sha  $outdir/$upfile" | sha256sum -c --quiet - ||
      die "upstream source sha256 mismatch: $upfile"
    published+=("$upfile")
  fi
  : >"$outdir/SOURCE-MANIFEST.txt"
  printf 'package: %s %s (%s)\nrecipe: %s/pkbuilds/%s at %s\n' "$pkg" "$ver" "$lic" "$RECIPES_REPO" "$recipe_path" "$recipe_commit" >>"$outdir/SOURCE-MANIFEST.txt"
  [[ $upstream_url != - ]] && printf 'upstream: %s (sha256 %s)\n' "$upstream_url" "$upstream_sha" >>"$outdir/SOURCE-MANIFEST.txt"
  (cd "$outdir" && sha256sum "${published[@]}" >>SOURCE-MANIFEST.txt)
  source_lines[$pkg]=$(printf '  sources/%s/%s/%s' "$pkg" "$ver" "$(IFS=,; echo "${published[*]}")")
done

# Records.
(
  cd "$work/out"
  sha256sum omarchy.db omarchy.db.tar.gz ./*.pkg.tar.* ./*.pkg.tar.*.sig >SHA256SUMS 2>/dev/null || true
  find sources -type f | sort | xargs -r sha256sum >SOURCES.sha256
)
{
  printf 'Omarchy package mirror (%s/%s)\n' "$CHANNEL" "$ARCH"
  printf 'Upstream: %s/%s/%s\n' "$UPSTREAM" "$CHANNEL" "$ARCH"
  printf 'Mirrored: %s\n' "$(date -u +%FT%TZ)"
  printf 'Verified recipes in compliance/omarchy-recipes.tsv; corresponding source published under sources/.\n'
  printf 'Only packages under open licenses are included. Per-laptop firmware is excluded (LicenseRef-proprietary).\n\n'
  printf 'pkgname\tpkgver\tlicense\tfilename\tsha256\n'
  printf '%s\n' "${rows[@]}"
} >"$work/out/PROVENANCE.txt"
{
  printf '# Corresponding source published alongside the binaries (under sources/ in this directory)\n'
  printf 'Recipe repository: %s (verified commits in compliance/omarchy-recipes.tsv)\n\n' "$RECIPES_REPO"
  for row in "${rows[@]}"; do
    IFS=$'\t' read -r pkg ver lic fname sha <<<"$row"
    printf '%s %s (%s)\n%s\n' "$pkg" "$ver" "$lic" "${source_lines[$pkg]}"
  done
  printf '\nEach published source tree has a SOURCE-MANIFEST.txt with hashes and upstream URLs.\n'
} >"$work/out/SOURCES.txt"
cat >"$work/out/MIRROR-README.txt" <<EOF
Omarchy mirror for bootaarch ($CHANNEL/$ARCH)

A filtered subset of $UPSTREAM/$CHANNEL/$ARCH containing only the openly licensed packages bootaarch needs.
The packages and their signatures are byte-identical to upstream (signed by Omarchy's key; verify with
omarchy-keyring). omarchy.db is rebuilt for this subset and is unsigned: use SigLevel = Required DatabaseOptional.

pacman:
  [omarchy]
  Server = https://mirror.thinhammer.com/$PREFIX/$CHANNEL/\$arch

This is an independent mirror, not affiliated with or endorsed by Omarchy. Per-laptop OEM firmware packages are
deliberately not mirrored.
EOF

say "Mirrored packages:"
( cd "$work/out" && ls -1 )
dest=$DEST/$PREFIX/$CHANNEL/$ARCH
if [[ $DRY == yes ]]; then
  say "DRY-RUN: rclone copy $work/out -> $dest"
  exit 0
fi
command -v rclone >/dev/null || die "rclone is not installed"
rclone copy --s3-no-check-bucket "$work/out" "$dest" --checksum
say "Published to $dest"
