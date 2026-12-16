#!/bin/bash
# Gate an ISO release on redistribution compliance.
#
#   tools/compliance-check.sh check COMPLIANCE_DIR ISO_PATH [--release]
#
# The compliance record must match the one embedded in the ISO at /bootaarch-compliance (build-image.sh copies
# build/compliance/ there before making the ISO). The checker verifies that the file is a real ISO9660 image with an
# El Torito boot record, extracts the embedded record, and checks it - never a detached directory alone. A text file
# or an ISO without the embedded record cannot pass.
#
# COMPLIANCE_DIR contents:
#   package-manifest.txt      "name version" per line, from pacman -Q in the ISO's root
#   licenses/packages.tsv     name<TAB>version<TAB>license per installed package
#   licenses/                 the packages' license and notice texts
#   firmware-inventory.tsv    staged OEM firmware: name, version, sha256, URL, license (must have at least one row)
#   SOURCE_INVENTORY.tsv      corresponding-source location for every copyleft package
#   THIRD_PARTY_NOTICES.txt   human-readable notices shipped in the ISO
#   approved-firmware.tsv     copy of the repo's approve list used for this build
#
# Without --release findings are reported and the image is marked NOT CLEARED FOR PUBLIC REDISTRIBUTION (exit 0
# unless the record/ISO is structurally broken). With --release every finding fails, and every source URL must be
# reachable.
#
# Exit status: 0 pass, 1 fail.
set -uo pipefail

usage() { printf 'usage: %s check COMPLIANCE_DIR ISO_PATH [--release]\n' "$(basename "$0")" >&2; exit 2; }
[[ ${1:-} == check ]] || usage
[[ $# -ge 3 ]] || usage
dir=$2 image=$3 release=no
[[ ${4:-} == --release ]] && release=yes

failures=0
fail() { printf 'compliance: FAIL: %s\n' "$*" >&2; failures=$((failures + 1)); }
note() { printf 'compliance: %s\n' "$*" >&2; }
finding() {
  if [[ $release == yes ]]; then fail "$@"; else note "finding (not a release): $*"; fi
}

[[ -d $dir ]] || { fail "compliance directory $dir is missing"; exit 1; }
[[ -f $image && -s $image ]] || { fail "ISO missing or empty: $image"; exit 1; }

tmp=$(mktemp -d); trap 'chmod -R u+rwX "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT

# 0. The artifact must be a real ISO9660 image with an El Torito boot record.
iso_magic=$(dd if="$image" bs=1 skip=32769 count=5 2>/dev/null)
[[ $iso_magic == CD001 ]] || fail "not an ISO9660 image (missing CD001 primary volume descriptor): $image"
if ! grep -aq -m1 'EL TORITO SPECIFICATION' "$image"; then
  fail "no El Torito boot record in the ISO: $image"
fi

# Extract the compliance record embedded in the ISO and require it to match COMPLIANCE_DIR byte for byte.
embedded=$tmp/embedded
mkdir -p "$tmp/x"
if command -v xorriso >/dev/null; then
  xorriso -osirrox on -indev "$image" -extract /bootaarch-compliance "$tmp/x/bootaarch-compliance" >/dev/null 2>&1 || true
elif command -v bsdtar >/dev/null; then
  bsdtar -xf "$image" -C "$tmp/x" bootaarch-compliance >/dev/null 2>&1 || true
else
  fail "need xorriso or bsdtar to inspect the ISO"
fi
if [[ -d $tmp/x/bootaarch-compliance ]]; then
  embedded=$tmp/x/bootaarch-compliance
else
  fail "ISO has no embedded compliance record (/bootaarch-compliance)"
fi

rec=$embedded
if [[ -d $embedded ]]; then
  if ! diff -r -q "$dir" "$embedded" >/dev/null 2>&1; then
    fail "COMPLIANCE_DIR does not match the compliance record embedded in the ISO"
  fi
  rec=$embedded
fi
[[ -d $rec ]] || rec=$dir

# 1. package manifest
if [[ ! -s $rec/package-manifest.txt ]]; then
  fail "package-manifest.txt is missing or empty"
else
  for required in base linux-omarchy linux-firmware; do
    grep -qE "^${required}[[:space:]]" "$rec/package-manifest.txt" ||
      fail "package-manifest.txt does not list $required"
  done
fi

# 2. third-party notices
[[ -s $rec/THIRD_PARTY_NOTICES.txt ]] || fail "THIRD_PARTY_NOTICES.txt is missing or empty"

# 3. license texts (packages.tsv is a table, not a license text)
if [[ -z $(find "$rec/licenses" -type f ! -name packages.tsv 2>/dev/null | head -n 1) ]]; then
  fail "licenses/ contains no license or notice files"
fi

# 4. staged firmware must exist and every row (by exact sha256) must be approved
approved=${rec}/approved-firmware.tsv
[[ -f $approved ]] || approved="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/compliance/approved-firmware.tsv"
if [[ ! -s $rec/firmware-inventory.tsv ]]; then
  fail "firmware-inventory.tsv is missing or empty"
else
  fw_rows=$(awk -F'\t' 'NR>1 && NF>=5 && $1!="" && $1!="pkgname" {n++} END{print n+0}' "$rec/firmware-inventory.tsv")
  (( fw_rows > 0 )) || fail "firmware-inventory.tsv has no firmware package rows (header only)"
  while IFS=$'\t' read -r name ver sha url license; do
    [[ -z ${sha:-} || $name == pkgname || $name == \#* ]] && continue
    if [[ ! -f $approved ]] ||
       ! awk -F'\t' -v b="$sha" '!/^#/ && $1==b && $4=="approved" {ok=1} END{exit !ok}' "$approved"; then
      finding "firmware package not approved for redistribution: $name $ver ($sha)"
    fi
  done < <(tail -n +2 "$rec/firmware-inventory.tsv")
fi

# 5. every copyleft package needs a corresponding-source entry that is not PENDING
# Match SPDX-style license expressions: "(GPL-2.0-only AND MIT)", "MIT OR GPL-3.0-or-later", "GPL-2.0-only", etc.
copyleft_re='(^|[^[:alnum:]])(A?GPL|LGPL|MPL|CDDL|EPL|EUPL|OSL)([^[:alnum:]]|$)'
if [[ ! -s $rec/licenses/packages.tsv ]]; then
  fail "licenses/packages.tsv is missing or empty"
else
  if [[ ! -s $rec/SOURCE_INVENTORY.tsv ]]; then
    fail "SOURCE_INVENTORY.tsv is missing or empty"
  fi
  while IFS=$'\t' read -r name ver license; do
    [[ -n $name && $name != \#* && $name != pkgname ]] || continue
    if grep -qE "$copyleft_re" <<<"$license"; then
      row=""
      [[ -r $rec/SOURCE_INVENTORY.tsv ]] &&
        row=$(awk -F'\t' -v n="$name" -v v="$ver" '!/^#/ && $1==n && $2==v {print; exit}' "$rec/SOURCE_INVENTORY.tsv")
      if [[ -z $row ]]; then
        finding "copyleft package has no source entry: $name $ver ($license)"
      else
        url=$(cut -f4 <<<"$row")
        if [[ -z $url || $url == PENDING || $url == UNKNOWN ]]; then
          finding "copyleft package source is PENDING: $name $ver ($license)"
        elif [[ $release == yes ]]; then
          if ! curl -fsIL --max-time 20 -o /dev/null "$url"; then
            fail "corresponding source is not reachable (HTTP): $name $ver -> $url"
          fi
        fi
      fi
    fi
  done <"$rec/licenses/packages.tsv"
fi

# 6. release-only: branding of the artifact filename
if [[ $release == yes ]]; then
  base=$(basename "$image")
  [[ $base =~ ^bootaarch-[0-9]{8}\.iso$ ]] || fail "ISO filename is not bootaarch-<YYYYMMDD>.iso: $base"
fi

if (( failures > 0 )); then
  printf 'compliance: %d failure(s); %s\n' "$failures" \
    "$([[ $release == yes ]] && echo 'release blocked' || echo 'compliance directory or ISO is invalid')" >&2
  exit 1
fi
if [[ $release == yes ]]; then
  printf 'compliance: OK for public release: %s\n' "$(basename "$image")"
else
  printf 'compliance: NOT CLEARED FOR PUBLIC REDISTRIBUTION (development build; pass --release after approving)\n' >&2
fi
exit 0
