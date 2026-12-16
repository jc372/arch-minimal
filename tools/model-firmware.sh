#!/bin/bash
# Every Snapdragon laptop's own firmware, for the live system: what makes the stick work on any laptop Omarchy
# supports, not only the ones with a folder in models/.
#
#   tools/model-firmware.sh stage ROOT PACMAN_CONF CACHE
#       Downloads every per-laptop firmware package in [omarchy] (the *-firmware ones: each laptop's DSP, GPU and
#       modem firmware, which only its maker may distribute and linux-firmware doesn't have) into CACHE, and lays
#       their files out in the live system ROOT:
#         /usr/lib/bootaarch/firmware/       the files in each laptop's own folder (qcom/<chip>/<maker>/<model>/),
#                                               plus files named for one card (Cirrus speaker amps). The live boot
#                                               options add it to the kernel's firmware search (firmware_class.path):
#                                               a laptop's device tree names only its own folder, so each laptop
#                                               loads its own files and never another's.
#         /usr/lib/bootaarch/model-files/<folder>/
#                                               files a package puts in a shared place, such as the Zenbook A16's
#                                               Wi-Fi board data (ath12k/QCC2072/hw1.0/board.bin): applied at boot
#                                               only on the laptop whose device tree names <folder>
#                                               (files/live/bootaarch-model-files).
#         /usr/lib/bootaarch/model-firmware.txt   which packages and versions, for the record
#         /usr/share/bootaarch/firmware-inventory.tsv
#                                               pkgname, pkgver, package sha256, source URL and license of every
#                                               staged firmware package (build-image.sh ships it in the ISO)
#         /usr/share/bootaarch/firmware-licenses/<pkgname>/
#                                               every license and notice document from each firmware package
#       Nothing goes into /usr/lib/firmware itself, so the installer still sees which firmware the installed system
#       needs, and installs those packages from [omarchy] (install.sh, step 4).
#
#       Redistribution gate: OEM firmware is redistributed only when its package (exact sha256) is listed as
#       approved in compliance/approved-firmware.tsv. With BOOTAARCH_RELEASE=1 (build-image.sh --release) an
#       unapproved package stops the build; otherwise the build warns that it is not cleared for redistribution.
#       BOOTAARCH_PRINT_APPROVAL_ROWS=1 prints ready-to-review rows for compliance/approved-firmware.tsv (they are
#       NOT approvals: change the last field to 'approved' only after checking the package's redistribution terms).
#
#   tools/model-firmware.sh early ROOT DTBS_LIST DEST
#       The ADSP firmware each laptop's device tree needs before USB-C works, as plain files with SHA256SUMS in
#       DEST (the ISO's arch/aarch64/qcom-firmware): the boot image copies the one laptop's files from there before
#       it looks for the stick (files/qcom/qcom_early_startup.hook, Omarchy's design). Too big for the boot image.
set -Eeuo pipefail
die() { printf 'model-firmware.sh: %s\n' "$*" >&2; exit 1; }
as_root() { unshare --map-auto --map-root-user "$@"; }

# A firmware folder's name as a package "provides" it: qcom-firmware-<folder>, without qcom/, / as -, lower case.
# install.sh and files/live/bootaarch-model-files use the same rule.
folder_key() { local k=${1#qcom/}; k=${k//\//-}; printf '%s' "${k,,}"; }

# A file that carries license or notice text: anything under usr/share/licenses, or a licence-like name in usr/share/doc.
license_path() {
  local p=$1 b=${1##*/}; b=${b,,}
  [[ $p == usr/share/licenses/* && $p != */ ]] && return 0
  [[ $p == usr/share/doc/* ]] || return 1
  case $b in
    license|license.*|copying|copying.*|notice|notice.*|copyright|copyright.*|authors|patents|gpl|gpl.*|lgpl*)
      return 0 ;;
  esac
  return 1
}

approved_file=${BOOTAARCH_APPROVED_FIRMWARE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/compliance/approved-firmware.tsv}

stage() {
  local root=$1 conf=$2 cache=$3 db=$1/var/lib/pacman
  mkdir -p "$cache"
  # Every laptop's firmware package. linux-firmware-qcom is general, not one laptop's; the others aren't Snapdragon
  # laptops (Raspberry Pi, Apple, Aurora).
  mapfile -t packages < <(pacman --config "$conf" --dbpath "$db" -Sl omarchy | awk '{print $2}' | grep -E -- '-firmware$' |
    grep -vxE 'linux-firmware-qcom|raspberry-pi-.*|apple-.*|omarchy-aurora-firmware')
  (( ${#packages[@]} )) || die "[omarchy] lists no laptop firmware packages"
  # pkgs.omarchy.org stalls now and then: try again, keeping what already arrived.
  local try
  for try in 1 2 3 4 5 6; do
    as_root pacman --config "$conf" --dbpath "$db" --cachedir "$cache" --logfile /dev/null -Sw --noconfirm \
      --disable-download-timeout "${packages[@]}" >/dev/null 2>&1 && break
    (( try < 6 )) || die "couldn't download the laptop firmware packages"
  done
  mapfile -t files < <(pacman --config "$conf" --dbpath "$db" -Sp --print-format '%f' "${packages[@]}")

  local out=$root/usr/lib/bootaarch share=$root/usr/share/bootaarch
  as_root rm -rf "$out/firmware" "$out/model-files" "$out/model-firmware.txt" \
    "$share/firmware-licenses" "$share/firmware-inventory.tsv"
  local tmp; tmp=$(mktemp -d); trap 'as_root rm -rf "$tmp"' RETURN
  local file name version sha url license provides f rel key own=0 shared=0 index=0 lic
  : >"$tmp/list"
  printf 'pkgname\tpkgver\tpkgsha256\tsource_url\tlicense\n' >"$tmp/inventory"
  for file in "${files[@]}"; do
    [[ -s $cache/$file ]] || die "$file wasn't downloaded"
    name=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^pkgname = //p')
    version=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^pkgver = //p')
    sha=$(sha256sum "$cache/$file" | cut -d' ' -f1)
    url=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^url = //p')
    license=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^license = //p' | paste -sd ',' -)
    provides=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^provides = qcom-firmware-\([^=]*\).*/\1/p')
    printf '%s %s\n' "$name" "$version" >>"$tmp/list"
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$version" "$sha" "${url:-UNKNOWN}" "${license:-UNKNOWN}" \
      >>"$tmp/inventory"
    index=$((index + 1))
    lic=$tmp/licenses-$index
    : >"$lic"
    while IFS= read -r f; do
      if license_path "$f"; then
        printf '%s\t%s\n' "$f" "firmware-licenses/$name/${f#usr/}" >>"$lic"
        continue
      fi
      [[ $f == usr/lib/firmware/* && $f != */ ]] || continue
      rel=${f#usr/lib/firmware/}
      key=$(folder_key "${rel%/*}")
      if grep -qxF "$key" <<<"$provides" || [[ $rel == cirrus/* ]]; then
        printf '%s\t%s\n' "$f" "firmware/$rel" >>"$tmp/own"; own=$((own + 1))
      else
        # Somewhere shared: only for the laptop whose folder this package provides.
        local p; for p in $provides; do printf '%s\t%s\n' "$f" "model-files/$p/$rel" >>"$tmp/shared"; done
        shared=$((shared + 1))
      fi
    done < <(bsdtar -tf "$cache/$file")
    printf '%s\t%s\n' "$cache/$file" "$lic" >>"$tmp/packages"
  done

  # Redistribution gate: only explicitly approved package versions may go into a public release.
  if [[ ${BOOTAARCH_PRINT_APPROVAL_ROWS:-0} == 1 ]]; then
    printf "# Review each package's redistribution terms, then change PENDING-REVIEW to approved.\n" >&2
    awk -F'\t' 'NR>1 { print $3 "\t" $1 "\t" $2 "\tPENDING-REVIEW" }' "$tmp/inventory"
  fi
  if [[ ${BOOTAARCH_RELEASE:-0} == 1 ]]; then
    local unapproved=() row_name row_ver row_sha
    while IFS=$'\t' read -r row_name row_ver row_sha _ _; do
      [[ -n $row_sha ]] || continue
      if [[ ! -f $approved_file ]] ||
         ! awk -F'\t' -v b="$row_sha" '!/^#/ && $1==b && $4=="approved" {ok=1} END{exit !ok}' "$approved_file"; then
        unapproved+=("$row_name $row_ver $row_sha")
      fi
    done < <(tail -n +2 "$tmp/inventory")
    if (( ${#unapproved[@]} )); then
      printf 'model-firmware.sh: not approved for public redistribution (compliance/approved-firmware.tsv):\n' >&2
      printf '  %s\n' "${unapproved[@]}" >&2
      die "verify each package's redistribution rights and approve it before a public release"
    fi
  else
    printf '  WARNING: NOT CLEARED FOR PUBLIC REDISTRIBUTION: private build, firmware packages not checked against\n' >&2
    printf '  compliance/approved-firmware.tsv (use --release only after the inventory is approved)\n' >&2
  fi

  # Unpacked as root in the image (root-owned files), each file to its place.
  as_root bash -s "$tmp" "$out" "$share" <<'EOF'
set -eu
tmp=$1 out=$2 share=$3
while IFS="$(printf '\t')" read -r package lic; do
  mkdir -p "$tmp/x"
  bsdtar -xf "$package" -C "$tmp/x" usr/lib/firmware 2>/dev/null || true
  bsdtar -xf "$package" -C "$tmp/x" usr/share 2>/dev/null || true
  for list in own shared; do
    [ -s "$tmp/$list" ] || continue
    while IFS="$(printf '\t')" read -r from to; do
      [ -e "$tmp/x/$from" ] || continue
      install -Dm0644 "$tmp/x/$from" "$out/$to"
    done <"$tmp/$list"
  done
  if [ -s "$lic" ]; then
    while IFS="$(printf '\t')" read -r from to; do
      [ -e "$tmp/x/$from" ] || continue
      install -Dm0644 "$tmp/x/$from" "$share/$to"
    done <"$lic"
  fi
  rm -rf "$tmp/x"
done <"$tmp/packages"
install -Dm0644 "$tmp/list" "$out/model-firmware.txt"
install -Dm0644 "$tmp/inventory" "$share/firmware-inventory.tsv"
EOF
  printf '  %d laptop firmware packages: %d files in their own folders, %d placed per laptop at boot, %s\n' \
    "${#files[@]}" "$own" "$shared" "$(du -sh "$out/firmware" | cut -f1)"
  printf '  inventory and license texts: %s, %s\n' "$share/firmware-inventory.tsv" "$share/firmware-licenses"
}

early() {
  local root=$1 dtbs=$2 dest=$3 name s n=0
  mkdir -p "$dest"
  : >"$dest/SHA256SUMS"
  while IFS= read -r name; do
    [[ -n $name ]] || continue
    for s in '' .xz .zst; do
      [[ -f $root/usr/lib/firmware/$name$s ]] && continue 2   # linux-firmware has it: the boot image carries it
      if [[ -f $root/usr/lib/bootaarch/firmware/$name$s ]]; then
        install -Dm0644 "$root/usr/lib/bootaarch/firmware/$name$s" "$dest/$name$s"
        (cd "$dest" && sha256sum "$name$s" >>SHA256SUMS)
        n=$((n + 1))
        continue 2
      fi
    done
  done < <(arch-chroot -N "$root" python3 /usr/lib/initcpio/qcom-early-firmware.py --required "$dtbs")
  printf '  ADSP firmware for the early USB-C start: %d files, %s\n' "$n" "$(du -sh "$dest" | cut -f1)"
}

case ${1:-} in
  stage) (( $# == 4 )) || die "usage: stage ROOT PACMAN_CONF CACHE"; stage "$2" "$3" "$4" ;;
  early) (( $# == 4 )) || die "usage: early ROOT DTBS_LIST DEST"; early "$2" "$3" "$4" ;;
  *) die "usage: model-firmware.sh stage|early ..." ;;
esac
