#!/bin/bash
# arch-minimal: install Arch Linux ARM with a lean KDE Plasma desktop on a Snapdragon laptop, one step at a time.
#
# Where: only into unallocated space. Existing partitions (Windows, recovery, other systems) are never changed,
# and if there isn't enough unallocated space it stops before changing anything.
#
# What you get: the base system, the kernel, device trees and firmware for your laptop, the Limine bootloader,
# NetworkManager, sudo and one user, and a lean KDE Plasma desktop. Apps come later, from the desktop.
# Packages already on the stick are used from there (the same signed files); the rest is downloaded.
#
# Where it comes from (each step prints this again before it is used):
#   [omarchy]              kernel (linux-omarchy), device trees, Snapdragon firmware, laptop support packages
#   [core] [extra] [alarm] everything else, from Arch Linux ARM, through the mirror you choose
#
# Every command that changes something is printed before it runs, and the whole run is logged to
# /var/log/arch-minimal-install.log on the new system. Passwords are typed into the programs that need them
# (cryptsetup, passwd) and never pass through this script or its log.
#
#   bash install.sh             install, asking before each step
#   DRY_RUN=1 bash install.sh   ask every question and print every command, but change nothing
#
# Read it top to bottom: the steps run in the order they are written.
set -Eeuo pipefail   # -E: the clean-up after a failure (rollback) also runs for failures inside functions

here=$(cd "$(dirname "$0")" && pwd)
DRY_RUN=${DRY_RUN:-0}
TARGET=/mnt/arch-minimal
LOG=/tmp/arch-minimal-install.log
WORK=/tmp/arch-minimal          # pacman databases for the plan, outside the live system's own
BTRFS_OPTS=noatime,compress=zstd:1
MAPPER=root
MIN_GIB=32                     # the least unallocated space it installs into: 2 GiB EFI + 30 GiB system

# The packages every install gets. Your laptop's own packages are added from models/<laptop>/packages.txt.
PACKAGES=(
  base archlinuxarm-keyring omarchy-keyring            # the system and the keys that sign its packages
  linux-omarchy linux-omarchy-dtbs systemd-stub-omarchy # kernel, device trees, boot image stub
  linux-firmware linux-firmware-qcom ath12k-board-fallback
  mkinitcpio systemd-ukify limine limine-mkinitcpio-hook efibootmgr
  btrfs-progs dosfstools cryptsetup
  networkmanager sudo nano man-db
  zram-generator                                        # compressed swap in memory
)

# The desktop: a lean KDE Plasma, the set the Zenbook A16 runs. No apps beyond a terminal, a file manager and a
# browser; those come later, from the desktop. (chromium comes from [omarchy], whose build can use Snapdragon's
# video decoder.)
DESKTOP=(
  plasma-desktop sddm sddm-kcm plasma-nm plasma-pa powerdevil bluedevil kscreen   # desktop, login, settings
  kde-gtk-config breeze-gtk xdg-desktop-portal-kde xdg-user-dirs                  # GTK apps and portals
  pipewire pipewire-alsa pipewire-pulse pipewire-jack pipewire-libcamera wireplumber  # sound and cameras
  bluez bluez-utils power-profiles-daemon                                         # Bluetooth, power modes
  noto-fonts noto-fonts-cjk-vf noto-fonts-emoji                                   # fonts for every script
  konsole dolphin chromium                                                        # terminal, files, browser
  qt6-declarative python polkit                                                   # what Apps & Helpers needs
)

# ── helpers ────────────────────────────────────────────────────────────────────────────────────────────────────

say()  { printf '%s\n' "$*"; }
step() { printf '\n\033[1m━━ %s\033[0m\n' "$*"; }
die()  { printf '\ninstall.sh: %s\n' "$*" >&2; exit 1; }

# Prints a command, then runs it (or only prints it with DRY_RUN=1).
run() {
  printf '  \033[36m$ %s\033[0m\n' "$*"
  [[ $DRY_RUN == 1 ]] || "$@"
}

write() {   # write FILE: the text comes from stdin, and is shown before it's written
  local text; text=$(cat)
  say "  $1:"; sed 's/^/    | /' <<<"$text"
  [[ $DRY_RUN == 1 ]] || { install -d "$(dirname "$1")"; printf '%s\n' "$text" >"$1"; }
}

# Waits for Enter, so each step can be read before it runs.
pause() { read -rp "  Press Enter to continue, or Ctrl+C to stop. " _; }

# ask VAR "question" default
ask() {
  local answer
  read -rp "  $2 [$3]: " answer
  printf -v "$1" '%s' "${answer:-$3}"
}

# pacman reading the plan's own databases, not the live system's.
plan_pacman() { pacman --config "$WORK/pacman.conf" --dbpath "$WORK/db" "$@"; }

# ── 1. What this does ──────────────────────────────────────────────────────────────────────────────────────────

[[ $EUID -eq 0 ]] || die "run as root"
mkdir -p "$WORK/db"
exec > >(tee -a "$LOG") 2>&1

step "1. What this does"
sed -n '2,16p' "$0" | sed 's/^# \{0,1\}/  /'
[[ $DRY_RUN == 1 ]] && say "" && say "  DRY RUN: nothing will be changed."
pause

# ── 2. Checks ──────────────────────────────────────────────────────────────────────────────────────────────────

step "2. Checks"
[[ $(uname -m) == aarch64 ]] || die "this installer is for aarch64 (ARM) computers; this one is $(uname -m)"
say "  aarch64: yes"
[[ -d /sys/firmware/efi ]] || die "not started in UEFI mode"
say "  UEFI: yes"
# Right after the stick starts, the network may still be coming up: wait up to 30 seconds for it.
online() { curl -fsS -o /dev/null --max-time 10 https://pkgs.omarchy.org/ 2>/dev/null; }
if ! online; then
  printf '  Waiting for the network'
  for _ in {1..10}; do sleep 3; printf '.'; online && break; done
  echo
fi
if ! online; then
  say "  No network. Connect first, then run this again:"
  say "    nmtui                 (menus)   or   nmcli device wifi connect NAME --ask"
  die "no network"
fi
say "  network: yes"
run timedatectl set-ntp true

# ── 3. Package sources ─────────────────────────────────────────────────────────────────────────────────────────

step "3. Package sources"
say "  The kernel and laptop support come from Omarchy's package repo. Pick its channel:"
say "    stable  released and tested (default)"
say "    rc      release candidates: newer, less tested"
ask CHANNEL "Omarchy channel" stable
[[ $CHANNEL == stable || $CHANNEL == rc ]] || die "channel must be stable or rc"

# Omarchy keeps a copy of Arch Linux ARM taken when each of its channels was tested. Arch Linux ARM's own
# mirrors are newer, but that combination with Omarchy's kernel hasn't been tested by anyone yet.
case $CHANNEL in
  stable) SNAPSHOT=https://arm-stable-mirror.omarchy.org ;;
  rc)     SNAPSHOT=https://arm-rc-mirror.omarchy.org ;;
esac
OFFICIAL=http://mirror.archlinuxarm.org   # plain HTTP; pacman checks every package's signature
dated() { curl -fsIL --max-time 10 "$1/aarch64/core/core.db" | sed -n 's/^[Ll]ast-[Mm]odified: *//p' | tail -1 | tr -d '\r'; }
say ""
say "  Arch Linux ARM (core, extra, alarm), from:"
say "    snapshot  Omarchy's copy tested with the $CHANNEL kernel, updated $(dated "$SNAPSHOT" || echo '?')"
say "    official  Arch Linux ARM's own mirrors, updated $(dated "$OFFICIAL" || echo '?')"
ask ARM_SOURCE "Arch Linux ARM from" snapshot
case $ARM_SOURCE in
  snapshot) MIRROR="$SNAPSHOT/\$arch/\$repo" ;;
  official) MIRROR="$OFFICIAL/\$arch/\$repo" ;;
  *) die "answer snapshot or official" ;;
esac

# The new system's pacman.conf. Order matters: pacman takes a package from the first repo that has it.
sed -e "s|@CHANNEL@|$CHANNEL|" "$here/pacman.conf" >"$WORK/pacman.conf"
say "Server = $MIRROR" >"$WORK/mirrorlist"
sed -i "s|@MIRRORLIST@|$WORK/mirrorlist|" "$WORK/pacman.conf"
# pacman doesn't put --root in front of its hook folder: without this line the install would run the stick's hooks,
# and not the new system's own (a laptop's device-tree fix, for one), which run on every later update.
sed -i "s|^\[options\]|[options]\nHookDir = $TARGET/etc/pacman.d/hooks/|" "$WORK/pacman.conf"
say ""
say "  The new system's /etc/pacman.conf repos, in the order pacman searches them:"
grep -E '^\[|^Server|^Include' "$WORK/pacman.conf" | grep -v '^\[options\]' | sed 's/^/    /'
say "    mirror: $MIRROR"
# Read-only, so it runs in a dry run too: it downloads the package lists into $WORK, for the plan.
printf '  \033[36m$ pacman --config %s --dbpath %s -Sy\033[0m\n' "$WORK/pacman.conf" "$WORK/db"
plan_pacman -Sy

# ── 4. Your laptop ─────────────────────────────────────────────────────────────────────────────────────────────

step "4. Your laptop"
FIRMWARE_NAME="$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null) $(cat /sys/class/dmi/id/product_name 2>/dev/null)"
# The live boot image installed this laptop's device tree if it has one: then the kernel sees a Qualcomm board.
SNAPDRAGON=no
grep -qa 'qcom,' /sys/firmware/devicetree/base/compatible 2>/dev/null && SNAPDRAGON=yes
say "  The firmware calls it: ${FIRMWARE_NAME:- (no name)}"
say "  Snapdragon device tree in use: $SNAPDRAGON"
MODEL=none
for file in "$here"/models/*/model.txt; do
  words=$(sed -n 's/^match: *//p' "$file")
  found=1
  for word in $words; do grep -qi -- "$word" <<<"$FIRMWARE_NAME" || found=0; done
  (( found )) && MODEL=$(basename "$(dirname "$file")")
done
MODEL_PACKAGES=()
if [[ $MODEL != none ]]; then
  say "  Settings for this laptop: models/$MODEL ($(sed -n 's/^name: *//p' "$here/models/$MODEL/model.txt"))"
  mapfile -t MODEL_PACKAGES < <(sed -e 's/#.*//' -e '/^\s*$/d' "$here/models/$MODEL/packages.txt" | awk '{print $1}')
elif [[ $SNAPDRAGON == yes ]]; then
  say "  No settings folder for this laptop. It gets Omarchy's general setup: the boot image carries every laptop's"
  say "  device tree and picks this one, as the live system did. Not tested on this model."
else
  say "  Not a Snapdragon laptop (a VM, or a board with its own firmware tables): no device tree is added."
fi

# Snapdragon: the fixes every Snapdragon laptop gets on Omarchy (files/snapdragon), and this laptop's firmware.
# Its device tree names the signed firmware its DSPs and GPU load. linux-firmware has some; Omarchy packages the rest
# per laptop, each package saying which folder it fills (it "provides" qcom-firmware-<folder>). Nothing is copied
# from Windows.
SNAPDRAGON_PACKAGES=()
SOC=other
ADSP_NOFW=no
if [[ $SNAPDRAGON == yes ]]; then
  compatible=$(tr '\0' ' ' </sys/firmware/devicetree/base/compatible)
  [[ $compatible =~ qcom,(x1e80100|x1p42100) ]] && SOC=x1
  [[ $compatible =~ qcom,(glymur|mahua|kalambo) ]] && SOC=x2
  SNAPDRAGON_PACKAGES=(vulkan-freedreno)   # Vulkan for the Adreno GPU
  # The public repos come first (pacman.conf), but the X2's sound profiles (A16, A14, Slim 7x) are only in Omarchy's
  # build of alsa-ucm-conf, upstream's newer code. Asked for by repo; later updates come from whichever is newer.
  [[ $SOC == x2 ]] && SNAPDRAGON_PACKAGES+=(omarchy/alsa-ucm-conf)
  have_firmware() {
    local f; for f in /usr/lib/firmware{/updates,}/"$1"{,.zst,.xz}; do [[ -e $f ]] && return 0; done; return 1; }
  missing=()
  while IFS= read -r -d '' node; do
    status=$(tr -d '\0' 2>/dev/null <"$(dirname "$node")/status" || echo okay)
    [[ $status == ok* ]] || continue
    while IFS= read -r -d '' name; do
      [[ -n $name ]] && ! have_firmware "$name" && missing+=("$name")
    done <"$node"
  done < <(find /sys/firmware/devicetree/base -name firmware-name -print0 2>/dev/null)
  unresolved=()
  for folder in $(printf '%s\n' "${missing[@]}" | sed 's|/[^/]*$||' | sort -u); do
    want="qcom-firmware-${folder#qcom/}"; want=${want//\//-}; want=${want,,}
    if package=$(plan_pacman -Sp --print-format '%n' "$want" 2>/dev/null | tail -1) && [[ -n $package ]]; then
      SNAPDRAGON_PACKAGES+=("$package")
      # The same laptop's audio tuning, sensors and support packages, when Omarchy has them.
      for extra in audio support sensors; do
        sibling=${package%-firmware}-$extra
        plan_pacman -Sp "$sibling" >/dev/null 2>&1 && SNAPDRAGON_PACKAGES+=("$sibling")
      done
    else
      unresolved+=("$folder")
    fi
  done
  mapfile -t SNAPDRAGON_PACKAGES < <(printf '%s\n' "${SNAPDRAGON_PACKAGES[@]}" | grep -vxF -f <(printf '%s\n' "${MODEL_PACKAGES[@]}" "") | awk '!seen[$0]++')
  say "  Snapdragon chip family: $SOC"
  say "  Firmware the device tree names that linux-firmware doesn't have: ${#missing[@]} files"
  say "  Snapdragon packages: ${SNAPDRAGON_PACKAGES[*]}"
  if (( ${#unresolved[@]} )); then
    say "  No package has firmware for: ${unresolved[*]}"
    if printf '%s\n' "${missing[@]}" | grep -q adsp; then
      ADSP_NOFW=yes
      say "  Its audio DSP firmware is among them, so the DSP driver stays off (sound and battery readings need it)."
    fi
  fi
fi

# ── 5. Where to install: unallocated space only ────────────────────────────────────────────────────────────────

step "5. Where to install: unallocated space only"
say "  This installer never changes, moves, resizes or formats a partition that already exists. It adds two new"
say "  partitions in space no partition uses, and checks afterwards that every existing partition is unchanged."
say "  If no disk has $MIN_GIB GiB of unallocated space in one piece, it stops. Make room first, for example by"
say "  shrinking Windows' partition in Windows' Disk Management."
BOOTED_FROM=$(findmnt -no SOURCE /run/archiso/bootmnt 2>/dev/null || findmnt -no SOURCE / 2>/dev/null || true)
BOOTED_FROM=$(lsblk -no PKNAME "$BOOTED_FROM" 2>/dev/null | head -1 || true)

# The largest unallocated region of a GPT disk, as "start_sector sectors", from sfdisk's read-only free list.
largest_free() {
  sfdisk --list-free --quiet "$1" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && $3 > best {best = $3; start = $1} END {if (best) print start, best}'
}
say ""
say "  Disks (the stick this runs from is left out):"
CANDIDATES=()
while read -r name size model; do
  [[ $name == "$BOOTED_FROM" ]] && continue
  label=$(sfdisk --dump "/dev/$name" 2>/dev/null | sed -n 's/^label: *//p')
  free=$(largest_free "/dev/$name")
  sector=$(cat "/sys/block/$name/queue/logical_block_size")
  free_gib=0
  [[ -n $free ]] && free_gib=$(( ${free#* } * sector / 1024**3 ))
  note="largest unallocated space: $free_gib GiB"
  [[ $label == gpt ]] || note="partition table: ${label:-none} (only GPT disks are used)"
  say "    $name  $size  ${model:-}  —  $note"
  [[ $label == gpt ]] && (( free_gib >= MIN_GIB )) && CANDIDATES+=("$name")
done < <(lsblk -dno NAME,SIZE,MODEL -e 7,11,251,252 2>/dev/null)
if (( ${#CANDIDATES[@]} == 0 )); then
  die "no disk has $MIN_GIB GiB of unallocated space on a GPT partition table. Nothing was changed."
fi
ask DISK_NAME "Disk to install on" "${CANDIDATES[0]}"
[[ " ${CANDIDATES[*]} " == *" $DISK_NAME "* ]] || die "$DISK_NAME is not one of: ${CANDIDATES[*]}. Nothing was changed."
DISK=/dev/$DISK_NAME
SECTOR=$(cat "/sys/block/$DISK_NAME/queue/logical_block_size")
if lsblk -no MOUNTPOINTS "$DISK" | grep -q .; then
  die "something on $DISK is mounted; this installer only works on a disk nothing is using. Nothing was changed."
fi
read -r FREE_START FREE_SECTORS < <(largest_free "$DISK")
# Both new partitions start on a 1 MiB boundary, inside the free region, and the root ends at its end (rounded down).
MIB=$(( 1024 * 1024 / SECTOR ))
EFI_START=$(( (FREE_START + MIB - 1) / MIB * MIB ))
EFI_SECTORS=$(( 2048 * MIB ))                                  # 2 GiB: boot images with device trees are large
ROOT_START=$(( EFI_START + EFI_SECTORS ))
ROOT_SECTORS=$(( (FREE_START + FREE_SECTORS - ROOT_START) / MIB * MIB ))
(( ROOT_SECTORS * SECTOR >= (MIN_GIB - 2) * 1024**3 )) || die "the unallocated space is too small once aligned. Nothing was changed."

ask ENCRYPT "Encrypt the new system (asks a passphrase at every boot)" yes
ask NEW_HOSTNAME "Computer name" "arch"
ask NEW_USER "Your user name" "user"
[[ $NEW_USER =~ ^[a-z_][a-z0-9_-]*$ ]] || die "user names are lower-case letters, digits, - and _"
ask TIMEZONE "Time zone" "$(timedatectl show -p Timezone --value 2>/dev/null || echo UTC)"
[[ -f /usr/share/zoneinfo/$TIMEZONE ]] || die "unknown time zone $TIMEZONE"

# ── 6. The plan ────────────────────────────────────────────────────────────────────────────────────────────────

step "6. The plan: every package, and where it comes from"
ALL=("${PACKAGES[@]}" "${MODEL_PACKAGES[@]}" "${SNAPDRAGON_PACKAGES[@]}" "${DESKTOP[@]}")
# A text console can't scroll back, so this page fits one screen: what was asked for, then counts. The full list is
# one keypress away, and always goes into the log.
FULL_LIST=$(plan_pacman -Sp --print-format '%r/%n %v' "${ALL[@]}" | sort | column -t)
total=$(wc -l <<<"$FULL_LIST")
from_omarchy=$(grep -c '^omarchy/' <<<"$FULL_LIST" || true)
download=$(plan_pacman -Sp --print-format '%s' "${ALL[@]}" | awk '{t += $1} END {printf "%d", t / 1048576}')
BASE=("${PACKAGES[@]}" "${MODEL_PACKAGES[@]}" "${SNAPDRAGON_PACKAGES[@]}")
say "  The system, $(wc -w <<<"${BASE[*]}") packages (repo/package version):"
BASE_NAMES=("${BASE[@]##*/}")
plan_pacman -Sp --print-format '%r/%n %v' "${BASE[@]}" | grep -E "/($(IFS='|'; echo "${BASE_NAMES[*]}")) " | sort \
  | awk '{printf "%-34s %-22s\n", $1, $2}' | pr -2 -t -w 116 | expand | sed 's/^/    /'
say "  The desktop, KDE Plasma, ${#DESKTOP[@]} packages:"
printf '%s ' "${DESKTOP[@]}" | fold -s -w 110 | sed 's/^/    /'; say ""
cached=$(plan_pacman -Sp --print-format '%s' "${ALL[@]}" | grep -cx 0 || true)
say "  With what they need: $total packages, $from_omarchy from [omarchy] and $((total - from_omarchy)) from Arch Linux ARM."
say "  $cached of them are already on this stick, the same signed files, so about $download MiB is downloaded."
say "  pacman checks every package's signature either way."
# Public first: [omarchy] supplies only what Arch Linux ARM doesn't package, plus alsa-ucm-conf on X2 (asked by name).
say "  From [omarchy], because Arch Linux ARM doesn't package them (or, alsa-ucm-conf, lacks the X2 sound profiles):"
grep '^omarchy/' <<<"$FULL_LIST" | awk '{sub("^omarchy/", ""); printf "%s ", $1}' | fold -s -w 110 | sed 's/^/    /'; say ""
# Apps & Helpers, the app that opens at the first login, comes on the stick (packages/), built from its source.
APP_PACKAGES=()
for package in "$here"/packages/arch-apps-*.pkg.tar.zst; do [[ -f $package ]] && APP_PACKAGES+=("$package"); done
if (( ${#APP_PACKAGES[@]} )); then
  say "  Then from this stick: $(basename "${APP_PACKAGES[0]}"), Apps & Helpers. It opens once at the first login to"
  say "  add apps; built from github.com/jc372/arch-apps, not signed by a repo (its checksum is shown when it goes in)."
fi
printf '%s\n' "  The full list:" "$FULL_LIST" >>"$LOG"
ask READ_LIST "Read the full list of $total packages first? (q to come back)" no
[[ $READ_LIST == yes ]] && less -FX <<<"$FULL_LIST"
say ""
# Packages both publish: Arch Linux ARM's build is used, because its repos are listed first.
both=$(comm -12 <(plan_pacman -Sl omarchy | awk '{print $2}' | sort) <(plan_pacman -Sl core extra alarm | awk '{print $2}' | sort))
say "  $(wc -l <<<"$both") packages are in both Arch Linux ARM and [omarchy] (Chromium, Firefox, expat...): this system"
say "  takes Arch Linux ARM's build of them, now and in later installs$([[ " ${ALL[*]} " == *" omarchy/alsa-ucm-conf "* ]] && echo ", except alsa-ucm-conf as above")."
say ""
say "  $DISK now (all of this stays as it is):"
lsblk -o NAME,SIZE,FSTYPE,PARTLABEL "$DISK" | sed 's/^/    /'
say "  Added in its unallocated space:"
say "    ARCH_EFI   $(( EFI_SECTORS * SECTOR / 1024**3 )) GiB  new EFI partition (FAT32): Limine and the boot images. Windows' EFI partition is not touched."
say "    ARCH_ROOT  $(( ROOT_SECTORS * SECTOR / 1024**3 )) GiB  $([[ $ENCRYPT == yes ]] && echo 'LUKS2 encrypted, then ')btrfs: subvolumes @ (/), @home, @log, @pkg"
say "  The firmware gets a boot entry named \"Arch Linux\", added last: whatever starts first today still does,"
say "  and the setting LoaderFeatures, so the boot image never writes to Windows' EFI partition (step 11 explains)."
read -rp "  Type INSTALL to add the partitions and install: " answer
[[ $answer == INSTALL ]] || die "stopped; nothing was changed"

# ── 7. Add the partitions ──────────────────────────────────────────────────────────────────────────────────────

step "7. Add two partitions in the unallocated space of $DISK"
BEFORE=$(sfdisk --dump "$DISK")
say "  The partition table before, saved to /tmp/partition-table-before.txt (copied into the new system at the end):"
printf '%s\n' "$BEFORE" | tee /tmp/partition-table-before.txt | sed 's/^/    /'
NEW_PARTITIONS=()
# If anything fails from here on, remove only the partitions this run added, and leave the rest as they were.
rollback() {
  local status=$? number
  trap - ERR
  (( ${#NEW_PARTITIONS[@]} )) || exit $status
  say ""; say "  Something failed. Removing only the partitions this run added: ${NEW_PARTITIONS[*]}"
  mountpoint -q "$TARGET" && umount -R "$TARGET" || true
  [[ -e /dev/mapper/$MAPPER ]] && cryptsetup close "$MAPPER" || true
  for number in $(printf '%s\n' "${NEW_PARTITIONS[@]}" | sed 's/.*[^0-9]//' | sort -rn); do
    sfdisk --delete "$DISK" "$number" || true
  done
  partprobe "$DISK" 2>/dev/null || true
  [[ $(sfdisk --dump "$DISK") == "$BEFORE" ]] && say "  The partition table is back to how it was." ||
    say "  Check the partition table against /tmp/partition-table-before.txt"
  exit $status
}
trap rollback ERR
say "  New entries, appended to the table (sfdisk --append adds; it never rewrites existing entries):"
NEW_TABLE="start=$EFI_START, size=$EFI_SECTORS, type=U, name=ARCH_EFI
start=$ROOT_START, size=$ROOT_SECTORS, type=L, name=ARCH_ROOT"
sed 's/^/    | /' <<<"$NEW_TABLE"
if [[ $DRY_RUN == 1 ]]; then
  say "  (dry run: not written)"
  EFI_DEV=${DISK}-new-efi ROOT_PART=${DISK}-new-root
else
  printf '  \033[36m$ sfdisk --append %s\033[0m\n' "$DISK"
  sfdisk --quiet --append "$DISK" <<<"$NEW_TABLE"
  partprobe "$DISK" 2>/dev/null || true
  udevadm settle
  AFTER=$(sfdisk --dump "$DISK")
  # Every entry that was there before must be there now, character for character.
  while read -r line; do
    grep -qxF -- "$line" <<<"$AFTER" || { say "  CHANGED: $line"; false; }
  done < <(grep '^/dev/' <<<"$BEFORE")
  mapfile -t NEW_PARTITIONS < <(comm -13 <(grep '^/dev/' <<<"$BEFORE" | sort) <(grep '^/dev/' <<<"$AFTER" | sort) | awk '{print $1}')
  (( ${#NEW_PARTITIONS[@]} == 2 )) || { say "  expected 2 new partitions, found ${#NEW_PARTITIONS[@]}"; false; }
  new_lines=$(comm -13 <(grep '^/dev/' <<<"$BEFORE" | sort) <(grep '^/dev/' <<<"$AFTER" | sort))
  EFI_DEV=$(grep -F 'name="ARCH_EFI"' <<<"$new_lines" | awk '{print $1}')
  ROOT_PART=$(grep -F 'name="ARCH_ROOT"' <<<"$new_lines" | awk '{print $1}')
  [[ " ${NEW_PARTITIONS[*]} " == *" $EFI_DEV "* && " ${NEW_PARTITIONS[*]} " == *" $ROOT_PART "* ]] ||
    { say "  the new partitions aren't the ones named ARCH_EFI and ARCH_ROOT"; false; }
  [[ -b $EFI_DEV && -b $ROOT_PART ]] || { say "  $EFI_DEV or $ROOT_PART didn't appear"; false; }
  say "  Every existing partition is unchanged. New: $EFI_DEV (ARCH_EFI), $ROOT_PART (ARCH_ROOT)."
fi

step "Format the two new partitions"
run mkfs.fat -F 32 -n ARCH_EFI "$EFI_DEV"
ROOT_DEV=$ROOT_PART
if [[ $ENCRYPT == yes ]]; then
  say "  Choose the disk passphrase (asked at every boot):"
  run cryptsetup luksFormat --type luks2 --label ARCH_ROOT "$ROOT_PART"
  run cryptsetup open --allow-discards --persistent "$ROOT_PART" "$MAPPER"
  ROOT_DEV=/dev/mapper/$MAPPER
fi
run mkfs.btrfs -f -L arch "$ROOT_DEV"
run mount "$ROOT_DEV" /mnt
for subvolume in @ @home @log @pkg; do run btrfs subvolume create "/mnt/$subvolume"; done
run umount /mnt

step "Mount the new system at $TARGET"
run mkdir -p "$TARGET"
run mount -o "$BTRFS_OPTS,subvol=@" "$ROOT_DEV" "$TARGET"
run mkdir -p "$TARGET/home" "$TARGET/var/log" "$TARGET/var/cache/pacman/pkg" "$TARGET/boot"
run mount -o "$BTRFS_OPTS,subvol=@home" "$ROOT_DEV" "$TARGET/home"
run mount -o "$BTRFS_OPTS,subvol=@log"  "$ROOT_DEV" "$TARGET/var/log"
run mount -o "$BTRFS_OPTS,subvol=@pkg"  "$ROOT_DEV" "$TARGET/var/cache/pacman/pkg"
run mount -o fmask=0077,dmask=0077 "$EFI_DEV" "$TARGET/boot"

# ── 8. Boot settings, then the packages ────────────────────────────────────────────────────────────────────────

# These go in before the packages: installing the kernel runs Limine's hooks, which read them.
step "8. Boot settings"
# Arch's initramfs is systemd-based by default, and unlocks the disk with sd-encrypt (rd.luks.* options). A laptop
# whose tested settings use the older busybox initramfs (its HOOKS list "encrypt") keeps cryptdevice= instead.
INITRAMFS=systemd
if [[ $MODEL != none ]] && grep -qsE '^HOOKS=.*[( ]encrypt[ )]' "$here/models/$MODEL"/etc/mkinitcpio.conf.d/*.conf; then
  INITRAMFS=busybox
fi
LUKS_UUID=$(blkid -s UUID -o value "$ROOT_PART" 2>/dev/null || echo DRY-RUN)
if [[ $ENCRYPT == yes && $INITRAMFS == busybox ]]; then
  ROOT_OPTIONS="cryptdevice=UUID=$LUKS_UUID:$MAPPER:allow-discards root=/dev/mapper/$MAPPER"
elif [[ $ENCRYPT == yes ]]; then
  ROOT_OPTIONS="rd.luks.name=$LUKS_UUID=$MAPPER rd.luks.options=discard root=/dev/mapper/$MAPPER"
  write "$TARGET/etc/mkinitcpio.conf.d/10-arch-minimal.conf" <<'EOF'
# Written by arch-minimal's install.sh: Arch's default hooks, plus sd-encrypt to unlock the disk at boot.
HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt sd-luks-idle-poweroff filesystems fsck)
EOF
else
  ROOT_OPTIONS="root=UUID=$(blkid -s UUID -o value "$ROOT_DEV" || echo DRY-RUN)"
fi
# After a crash the laptop restarts on its own and waits at the passphrase prompt; on an OLED panel hours of a static
# screen burn in. Both kinds of initramfs power off after 5 minutes without the passphrase (files/luks-idle-poweroff).
# Installed even without encryption, since a laptop's tested HOOKS may list it; then it does nothing.
say "  Power off after 5 minutes at the disk passphrase prompt (files/luks-idle-poweroff):"
idle=$here/files/luks-idle-poweroff
run install -Dm644 "$idle/hooks/luks-idle-poweroff" "$TARGET/etc/initcpio/hooks/luks-idle-poweroff"
run install -Dm644 "$idle/install/luks-idle-poweroff" "$TARGET/etc/initcpio/install/luks-idle-poweroff"
run install -Dm644 "$idle/install/sd-luks-idle-poweroff" "$TARGET/etc/initcpio/install/sd-luks-idle-poweroff"
run install -Dm644 "$idle/luks-idle-poweroff.timer" "$TARGET/etc/initcpio/luks-idle-poweroff/luks-idle-poweroff.timer"
sed "s/@MAPPER@/$MAPPER/" "$idle/luks-idle-poweroff.service" | write "$TARGET/etc/initcpio/luks-idle-poweroff/luks-idle-poweroff.service"
BOOT_ORDER_BEFORE=$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: *//p')
write "$TARGET/etc/limine-entry-tool.d/00-arch-minimal.conf" <<EOF
# Written by arch-minimal's install.sh.
TARGET_OS_NAME="Arch Linux"
ESP_PATH="/boot"
ENABLE_UKI=yes
CUSTOM_UKI_NAME="arch"
ENABLE_LIMINE_FALLBACK=yes
# The new boot entry goes last: whatever the firmware starts first today (Windows) still starts first.
UEFI_BOOT_ORDER=last
# Limine looks only at this new EFI partition, where there's nothing else to find.
FIND_BOOTLOADERS=no
BOOT_ORDER="*, *fallback"
KERNEL_CMDLINE[default]+=" $ROOT_OPTIONS rootflags=subvol=@ rw rootfstype=btrfs"
# No automatic mounts of partitions systemd finds on its own, so Linux never mounts Windows' EFI partition.
KERNEL_CMDLINE[default]+=" systemd.gpt_auto=0"
EOF
if [[ $MODEL != none ]]; then
  say "  Laptop settings from models/$MODEL/etc:"
  (cd "$here/models/$MODEL/etc" && find . -type f | sed 's|^\.|    /etc|')
  run cp -rT "$here/models/$MODEL/etc" "$TARGET/etc"
elif [[ $SNAPDRAGON == yes ]]; then
  # The boot image carries every laptop's device tree and systemd-stub picks this one, as on the live system.
  # A pacman hook writes the list again whenever linux-omarchy-dtbs changes.
  run install -Dm755 "$here/files/arch-minimal-uki-conf" "$TARGET/usr/local/bin/arch-minimal-uki-conf"
  run install -Dm644 "$here/files/05-arch-minimal-uki-conf.hook" "$TARGET/etc/pacman.d/hooks/05-arch-minimal-uki-conf.hook"
fi
write "$TARGET/etc/systemd/zram-generator.conf" <"$here/files/zram-generator.conf"
if [[ $SNAPDRAGON == yes ]]; then
  say "  Snapdragon fixes, from Omarchy's setup for every Snapdragon laptop (files/snapdragon):"
  sd=$here/files/snapdragon
  write "$TARGET/etc/mkinitcpio.conf.d/20-snapdragon-platform.conf" <"$sd/20-snapdragon-platform.conf"
  [[ $SOC == x1 ]] && write "$TARGET/etc/mkinitcpio.conf.d/21-snapdragon-display.conf" <"$sd/21-snapdragon-x1-display.conf"
  [[ $SOC == x2 ]] && write "$TARGET/etc/mkinitcpio.conf.d/21-snapdragon-display.conf" <"$sd/21-snapdragon-x2-display.conf"
  write "$TARGET/etc/systemd/system.conf.d/60-snapdragon-reboot-watchdog.conf" <"$sd/60-snapdragon-reboot-watchdog.conf"
  write "$TARGET/etc/skel/.config/chromium-flags.conf" <"$sd/chromium-flags.conf"
  [[ $ADSP_NOFW == yes ]] && write "$TARGET/etc/modprobe.d/snapdragon-adsp-nofw.conf" <"$sd/snapdragon-adsp-nofw.conf"
  # Keep display and I/O resources on until their drivers load; no pointer authentication; don't wait for a TPM
  # these laptops don't expose; translate device memory access (Omarchy's kernel-params.sh).
  write "$TARGET/etc/limine-entry-tool.d/05-snapdragon.conf" <<'EOF'
# Written by arch-minimal's install.sh: Omarchy's kernel options for Snapdragon laptops (kernel-params.sh).
KERNEL_CMDLINE[default]+=" clk_ignore_unused pd_ignore_unused arm64.nopauth systemd.tpm2_wait=0 iommu.passthrough=0"
EOF
fi
write "$TARGET/etc/hostname" <<<"$NEW_HOSTNAME"
write "$TARGET/etc/vconsole.conf" <<<"KEYMAP=us"
pause

step "9. Download and install the packages"
# -c: use packages already on the stick (pacman verifies their signatures like downloaded ones).
run pacstrap -c -C "$WORK/pacman.conf" -K "$TARGET" "${ALL[@]}"
# Apps & Helpers, from the stick: it opens at the first login to add apps. Built from github.com/jc372/arch-apps by
# tools/build-arch-apps.sh; not from a signed repo, so its file name and checksum are shown here first.
for package in "${APP_PACKAGES[@]}"; do
  say "  $(basename "$package")  sha256 $(sha256sum "$package" | cut -c1-16)…"
  run pacman --config "$WORK/pacman.conf" --root "$TARGET" --cachedir "$TARGET/var/cache/pacman/pkg" \
    --noconfirm --needed -U "$package"
done
write "$TARGET/etc/pacman.d/mirrorlist" <<<"Server = $MIRROR"
write "$TARGET/etc/pacman.conf" < <(sed -e "s|$WORK/mirrorlist|/etc/pacman.d/mirrorlist|" -e '/^HookDir = /d' "$WORK/pacman.conf")

# ── 10. Settings inside the new system ─────────────────────────────────────────────────────────────────────────

step "10. Settings inside the new system"
[[ $DRY_RUN == 1 ]] || genfstab -U "$TARGET" | sed 's/,subvolid=[0-9]*//' >"$TARGET/etc/fstab"
say "  /etc/fstab written by genfstab"
chroot_run() { run arch-chroot "$TARGET" "$@"; }
chroot_run ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
chroot_run hwclock --systohc
chroot_run sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
chroot_run locale-gen
write "$TARGET/etc/locale.conf" <<<"LANG=en_US.UTF-8"
chroot_run pacman-key --init
chroot_run pacman-key --populate archlinuxarm omarchy
chroot_run useradd -m -G wheel -s /bin/bash "$NEW_USER"
write "$TARGET/etc/sudoers.d/10-wheel" <<<"%wheel ALL=(ALL:ALL) ALL"
run chmod 0440 "$TARGET/etc/sudoers.d/10-wheel"
chroot_run systemctl enable NetworkManager systemd-timesyncd fstrim.timer sddm bluetooth
say "  Password for $NEW_USER (root stays locked; use sudo):"
chroot_run passwd "$NEW_USER"
chroot_run passwd -l root

step "11. Boot image and Limine"
[[ $SNAPDRAGON == yes && $MODEL == none ]] && chroot_run /usr/local/bin/arch-minimal-uki-conf
chroot_run limine-mkinitcpio

# The boot image starts with systemd-stub, which at every boot refreshes a file loader/random-seed on the disk's
# *first* EFI partition: on a Windows laptop that's Windows' partition, not ours (found in this installer's VM test,
# 2026-12-12; the upstream fix, systemd PR 43818, was closed unmerged). The stub skips that when the firmware variable
# LoaderFeatures says the boot loader looks after the seed (bit 6). Setting it changes no partition, and the kernel
# still gets its randomness from the firmware. To undo: sudo chattr -i <the file below>, then rm it.
LOADER_FEATURES=/sys/firmware/efi/efivars/LoaderFeatures-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
if [[ -e $LOADER_FEATURES ]]; then
  say "  The firmware variable LoaderFeatures exists already (another boot loader set it); leaving it as it is."
else
  say "  Set LoaderFeatures = random seed handled (attributes 7, value 0x40), so the stub leaves Windows' partition alone:"
  printf "  \033[36m\$ printf '%s' > %s\033[0m\n" '\007\000\000\000\100\000\000\000\000\000\000\000' "$LOADER_FEATURES"
  [[ $DRY_RUN == 1 ]] || printf '\007\000\000\000\100\000\000\000\000\000\000\000' >"$LOADER_FEATURES"
fi
BOOT_ORDER_AFTER=$(efibootmgr 2>/dev/null | sed -n 's/^BootOrder: *//p')
say "  Firmware boot order before: ${BOOT_ORDER_BEFORE:-none}   after: ${BOOT_ORDER_AFTER:-none}"
if [[ -n $BOOT_ORDER_BEFORE && ${BOOT_ORDER_AFTER%%,*} != "${BOOT_ORDER_BEFORE%%,*}" ]]; then
  rest=$(tr ',' '\n' <<<"$BOOT_ORDER_AFTER" | grep -vx "${BOOT_ORDER_BEFORE%%,*}" | paste -sd,)
  run efibootmgr --bootorder "${BOOT_ORDER_BEFORE%%,*}${rest:+,$rest}"
fi
trap - ERR
[[ $DRY_RUN == 1 ]] || cp /tmp/partition-table-before.txt "$TARGET/var/log/partition-table-before-arch-minimal.txt"

# ── Done ───────────────────────────────────────────────────────────────────────────────────────────────────────

step "Done"
[[ $DRY_RUN == 1 ]] || cp "$LOG" "$TARGET/var/log/arch-minimal-install.log"
cat <<EOF
  Installed in the unallocated space of $DISK. Take out the USB stick and restart.
  Pick "Arch Linux" in the firmware's boot menu; whatever started first before still does.

  How updates work on this system, honestly:
    sudo pacman -Syu updates everything at once: [omarchy] ($CHANNEL), then Arch Linux ARM ($ARM_SOURCE).
    When both have a package, Omarchy's build is used (the list in step 6).
    Never update only some packages (pacman -Sy then -S one package): Arch doesn't support partial updates.
    The kernel is linux-omarchy. A kernel update rebuilds the boot image automatically (limine-mkinitcpio-hook).

  After the restart: Plasma's login screen. Log in as $NEW_USER; Wi-Fi is in the panel's network icon.
  This install's log: /var/log/arch-minimal-install.log
EOF
