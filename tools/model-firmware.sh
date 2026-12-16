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
#       Nothing goes into /usr/lib/firmware itself, so the installer still sees which firmware the installed system
#       needs, and installs those packages from [omarchy] (install.sh, step 4).
#
#   tools/model-firmware.sh early ROOT FIRMWARE_REPORT DEST
#       The ADSP firmware not included by mkinitcpio, as plain files with SHA256SUMS in
#       DEST (the ISO's arch/aarch64/qcom-firmware): the boot image copies the one laptop's files from there before
#       it looks for the stick (files/qcom/qcom_early_startup.hook, Omarchy's design). Too big for the boot image.
set -Eeuo pipefail
die() { printf 'model-firmware.sh: %s\n' "$*" >&2; exit 1; }
as_root() { unshare --map-auto --map-root-user "$@"; }

# A firmware folder's name as a package "provides" it: qcom-firmware-<folder>, without qcom/, / as -, lower case.
# install.sh and files/live/bootaarch-model-files use the same rule.
folder_key() { local k=${1#qcom/}; k=${k//\//-}; printf '%s' "${k,,}"; }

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
  echo "Downloading ${#packages[@]} laptop firmware packages (about 1 GB the first time; later builds reuse the cache)."
  for try in 1 2 3 4 5 6; do
    as_root pacman --config "$conf" --dbpath "$db" --cachedir "$cache" --logfile /dev/null -Sw --noconfirm \
      --disable-download-timeout "${packages[@]}" && break
    (( try < 6 )) || die "couldn't download the laptop firmware packages"
    echo "The download stopped; retrying ($try of 5), keeping what already arrived."
  done
  echo "Download finished; unpacking each package files (a few minutes)."
  mapfile -t files < <(pacman --config "$conf" --dbpath "$db" -Sp --print-format '%f' "${packages[@]}")

  local out=$root/usr/lib/bootaarch
  as_root rm -rf "$out/firmware" "$out/model-files" "$out/model-firmware.txt"
  local tmp; tmp=$(mktemp -d); trap 'as_root rm -rf "$tmp"' RETURN
  local file name version provides f rel key own=0 shared=0
  : >"$tmp/list"
  for file in "${files[@]}"; do
    [[ -s $cache/$file ]] || die "$file wasn't downloaded"
    name=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^pkgname = //p')
    version=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^pkgver = //p')
    provides=$(bsdtar -xOf "$cache/$file" .PKGINFO | sed -n 's/^provides = qcom-firmware-\([^=]*\).*/\1/p')
    printf '%s %s\n' "$name" "$version" >>"$tmp/list"
    while IFS= read -r f; do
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
    printf '%s\n' "$cache/$file" >>"$tmp/packages"
  done
  # Unpacked as root in the image (root-owned files), each file to its place.
  as_root bash -s "$tmp" "$out" <<'EOF'
set -eu
tmp=$1 out=$2
while IFS= read -r package; do
  mkdir -p "$tmp/x"; bsdtar -xf "$package" -C "$tmp/x" usr/lib/firmware 2>/dev/null || true
  for list in own shared; do
    [ -s "$tmp/$list" ] || continue
    while IFS="$(printf '\t')" read -r from to; do
      [ -e "$tmp/x/$from" ] || continue
      install -Dm0644 "$tmp/x/$from" "$out/$to"
    done <"$tmp/$list"
  done
  rm -rf "$tmp/x"
done <"$tmp/packages"
install -Dm0644 "$tmp/list" "$out/model-firmware.txt"
EOF
  printf '  %d laptop firmware packages: %d files in their own folders, %d placed per laptop at boot, %s\n' \
    "${#files[@]}" "$own" "$shared" "$(du -sh "$out/firmware" | cut -f1)"
}

early() {
  local root=$1 report=$2 dest=$3 name s status
  local n=0 embedded=0 missing=0
  [[ -s $report ]] || die "mkinitcpio did not produce its required firmware report"
  mkdir -p "$dest"
  : >"$dest/SHA256SUMS"
  while IFS=$'\t' read -r status name; do
    [[ -n $name && $name != /* && $name != *../* ]] || die "invalid firmware report entry"
    case $status in
      initramfs) embedded=$((embedded + 1)); continue ;;
      external) ;;
      *) die "invalid firmware report status: $status" ;;
    esac
    for s in '' .xz .zst; do
      if [[ -s $root/usr/lib/bootaarch/firmware/$name$s ]]; then
        install -Dm0644 "$root/usr/lib/bootaarch/firmware/$name$s" "$dest/$name$s"
        (cd "$dest" && sha256sum "$name$s" >>SHA256SUMS)
        n=$((n + 1))
        continue 2
      fi
    done
    printf '  WARNING: Qualcomm early firmware not available in initramfs or on ISO: %s\n' "$name" >&2
    missing=$((missing + 1))
  done <"$report"
  if (( n > 0 )); then
    (cd "$dest" && sha256sum --quiet -c SHA256SUMS) || die "staged firmware verification failed"
  fi
  printf '  ADSP firmware coverage: %d in initramfs, %d on ISO (%s), %d unavailable\n' \
    "$embedded" "$n" "$(du -sh "$dest" | cut -f1)" "$missing"
}

case ${1:-} in
  stage) (( $# == 4 )) || die "usage: stage ROOT PACMAN_CONF CACHE"; stage "$2" "$3" "$4" ;;
  early) (( $# == 4 )) || die "usage: early ROOT FIRMWARE_REPORT DEST"; early "$2" "$3" "$4" ;;
  *) die "usage: model-firmware.sh stage|early ..." ;;
esac
