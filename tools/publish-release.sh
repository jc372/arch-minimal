#!/bin/bash
# Publish a finished bootaarch release to object storage (Cloudflare R2 via rclone) after the compliance gate passes.
#
#   tools/publish-release.sh build/bootaarch-YYYYMMDD.iso [--remote R2:bucket] [--prefix bootaarch] [--dry-run]
#
# Required: the ISO, its .sha256 beside it, and the dated compliance directory build/compliance-YYYYMMDD/ that
# build-image.sh left beside the ISO. The script refuses to upload unless
#   tools/compliance-check.sh check build/compliance-YYYYMMDD/ ISO --release
# passes, so a release without approved firmware / resolved corresponding-source rows cannot be published.
#
# Environment:
#   R2_REMOTE     rclone remote and bucket (default: value of --remote, else $R2_REMOTE, else r2:thinhammer)
#   PREFIX        key prefix in the bucket (default: bootaarch)
#   SOURCES_DIR   optional directory of corresponding-source archives to upload under sources/ for this release
#
# Layout written to the bucket:
#   $PREFIX/releases/YYYYMMDD/bootaarch-YYYYMMDD.iso
#   $PREFIX/releases/YYYYMMDD/bootaarch-YYYYMMDD.iso.sha256
#   $PREFIX/releases/YYYYMMDD/compliance/        (manifest, licenses, inventories, notices)
#   $PREFIX/releases/YYYYMMDD/sources/...        (only if SOURCES_DIR is set)
#   $PREFIX/LATEST                                (date and sha256 of the newest published ISO)
# The ISO is 4 GB; direct R2 downloads have no egress fee (Cloudflare's edge cache skips files over 512 MB).
set -euo pipefail

die() { printf 'publish-release.sh: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

(( $# >= 1 )) || usage
image=${1:?Pass the ISO path}; shift
remote=${R2_REMOTE:-r2:thinhammer} prefix=${PREFIX:-bootaarch} dry=no
while (( $# )); do
  case $1 in
    --remote) remote=${2:?}; shift ;;
    --prefix) prefix=${2:?}; shift ;;
    --dry-run) dry=yes ;;
    -h|--help) usage ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

here=$(cd "$(dirname "$0")/.." && pwd)
[[ -f $image ]] || die "ISO not found: $image"
base=$(basename "$image")
[[ $base =~ ^bootaarch-([0-9]{8})\.iso$ ]] || die "ISO must be named bootaarch-YYYYMMDD.iso: $base"
date=${BASH_REMATCH[1]}
dir=$(dirname "$image")
compliance=${COMPLIANCE_DIR:-$dir/compliance-$date}
[[ -d $compliance ]] || die "compliance directory not found: $compliance (run build-image.sh first)"
sha_file=$image.sha256
[[ -f $sha_file ]] || die "checksum file not found: $sha_file"
sha=$(sha256sum "$image" | cut -d' ' -f1)
grep -q "$sha" "$sha_file" || die "$sha_file does not match the ISO's sha256 ($sha)"

"$here/tools/compliance-check.sh" check "$compliance" "$image" --release ||
  die "compliance gate failed: this release must not be published"

dest=$remote/$prefix/releases/$date
run() {
  if [[ $dry == yes ]]; then printf 'DRY-RUN:'; printf ' %q' "$@"; printf '\n'; else "$@"; fi
}
command -v rclone >/dev/null || [[ $dry == yes ]] || die "rclone is not installed"
run rclone copyto --s3-no-check-bucket "$image" "$dest/$base" --checksum
run rclone copyto --s3-no-check-bucket "$sha_file" "$dest/$base.sha256"
run rclone copy --s3-no-check-bucket "$compliance" "$dest/compliance" --checksum
if [[ -n ${SOURCES_DIR:-} ]]; then
  [[ -d $SOURCES_DIR ]] || die "SOURCES_DIR is not a directory: $SOURCES_DIR"
  run rclone copy --s3-no-check-bucket "$SOURCES_DIR" "$dest/sources" --checksum
fi
latest=$(mktemp); trap 'rm -f "$latest"' EXIT
printf 'release=%s\niso=%s\nsha256=%s\n' "$date" "$base" "$sha" >"$latest"
run rclone copyto --s3-no-check-bucket "$latest" "$remote/$prefix/LATEST"
if [[ $dry == yes ]]; then
  printf 'DRY-RUN: verify size of %s at %s\n' "$image" "$dest/$base"
else
  remote_size=$(rclone lsf --s3-no-check-bucket --format s "$dest/$base" | head -n1)
  local_size=$(stat -c %s "$image")
  [[ -n $remote_size && $remote_size == "$local_size" ]] ||
    die "uploaded ISO size ($remote_size) does not match the local file ($local_size)"
fi
printf 'published %s (%s) to %s\n' "$base" "$sha" "$dest"
