#!/bin/bash
# Gate an ISO release on redistribution compliance.
#
#   tools/compliance-check.sh check COMPLIANCE_DIR ISO_PATH [--release]
#
# COMPLIANCE_DIR is what build-image.sh assembles in build/compliance/:
#   package-manifest.txt      "name version" per line, from pacman -Q in the ISO's root
#   licenses/packages.tsv     name<TAB>version<TAB>license per installed package
#   licenses/                 the packages' license and notice texts
#   firmware-inventory.tsv    staged OEM firmware: name, version, sha256, URL, license
#   SOURCE_INVENTORY.tsv      corresponding-source location for every copyleft package
#   THIRD_PARTY_NOTICES.txt   human-readable notices shipped in the ISO
#   approved-firmware.tsv     copy of the repo's approve list used for this build
#
# Without --release every finding is reported and the image is marked NOT CLEARED FOR PUBLIC REDISTRIBUTION; the
# exit status is still 0 for a private development build that has findings, 1 for a broken compliance directory (see
# the check list). With --release every finding fails the build, and every source URL must be reachable.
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

# Report a finding only as a failure in release mode; otherwise just note it.
finding() {
  if [[ $release == yes ]]; then fail "$@"; else note "finding (not a release): $*"; fi
}

[[ -d $dir ]] || { fail "compliance directory $dir is missing"; exit 1; }

# 1. package manifest
if [[ ! -s $dir/package-manifest.txt ]]; then
  fail "package-manifest.txt is missing or empty"
else
  for required in base linux-omarchy linux-firmware; do
    grep -qE "^${required}[[:space:]]" "$dir/package-manifest.txt" ||
      fail "package-manifest.txt does not list $required"
  done
fi

# 2. third-party notices
[[ -s $dir/THIRD_PARTY_NOTICES.txt ]] || fail "THIRD_PARTY_NOTICES.txt is missing or empty"

# 3. license texts
if [[ -z $(find "$dir/licenses" -type f ! -name packages.tsv 2>/dev/null | head -n 1) ]]; then
  fail "licenses/ contains no license or notice files"
fi

# 4. every staged firmware package (by exact sha256) must be approved
approved=${dir}/approved-firmware.tsv
[[ -f $approved ]] || approved="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/compliance/approved-firmware.tsv"
if [[ ! -s $dir/firmware-inventory.tsv ]]; then
  fail "firmware-inventory.tsv is missing or empty"
else
  while IFS=$'\t' read -r name ver sha url license; do
    [[ $name == pkgname || -z ${sha:-} ]] && continue
    if [[ ! -f $approved ]] ||
       ! awk -F'\t' -v b="$sha" '!/^#/ && $1==b && $4=="approved" {ok=1} END{exit !ok}' "$approved"; then
      finding "firmware package not approved for redistribution: $name $ver ($sha)"
    fi
  done < <(tail -n +2 "$dir/firmware-inventory.tsv")
fi

# 5. every copyleft package needs a corresponding-source entry that is not PENDING
copyleft_re='(^|[,[:space:]])(A?GPL|LGPL|MPL|CDDL|EPL|EUPL|OSL|GPL)'
if [[ ! -s $dir/licenses/packages.tsv ]]; then
  fail "licenses/packages.tsv is missing or empty"
else
  if [[ ! -s $dir/SOURCE_INVENTORY.tsv ]]; then
    fail "SOURCE_INVENTORY.tsv is missing or empty"
  fi
  while IFS=$'\t' read -r name ver license; do
    [[ -n $name && $name != \#* && $name != pkgname ]] || continue
    if grep -qE "$copyleft_re" <<<"$license"; then
      row=""
      [[ -r $dir/SOURCE_INVENTORY.tsv ]] &&
        row=$(awk -F'\t' -v n="$name" -v v="$ver" '!/^#/ && $1==n && $2==v {print; exit}' "$dir/SOURCE_INVENTORY.tsv")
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
  done <"$dir/licenses/packages.tsv"
fi

# 6. release-only checks: ISO name and source reachability were handled above.
if [[ $release == yes ]]; then
  base=$(basename "$image")
  [[ $base =~ ^bootaarch-[0-9]{8}\.iso$ ]] || fail "ISO filename is not bootaarch-<YYYYMMDD>.iso: $base"
  [[ -s $image ]] || fail "ISO file missing: $image"
fi

if (( failures > 0 )); then
  printf 'compliance: %d failure(s); %s\n' "$failures" \
    "$([[ $release == yes ]] && echo 'release blocked' || echo 'compliance directory is incomplete')" >&2
  exit 1
fi
if [[ $release == yes ]]; then
  printf 'compliance: OK for public release: %s\n' "$(basename "$image")"
else
  printf 'compliance: NOT CLEARED FOR PUBLIC REDISTRIBUTION (development build; pass --release after approving)\n' >&2
fi
exit 0
