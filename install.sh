#!/bin/bash
# arch-minimal: install a minimal Arch Linux ARM on a Snapdragon laptop, in plain text, one step at a time.
#
# What you get: the base system, the kernel, device trees and firmware for your laptop, the Limine bootloader,
# NetworkManager, sudo and one user. No desktop. Everything is downloaded during the install.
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
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
DRY_RUN=${DRY_RUN:-0}
TARGET=/mnt/arch-minimal
LOG=/tmp/arch-minimal-install.log
WORK=/tmp/arch-minimal          # pacman databases for the plan, outside the live system's own
BTRFS_OPTS=noatime,compress=zstd:1
MAPPER=root

# The packages every install gets. Your laptop's own packages are added from models/<laptop>/packages.txt.
PACKAGES=(
  base archlinuxarm-keyring omarchy-keyring            # the system and the keys that sign its packages
  linux-omarchy linux-omarchy-dtbs systemd-stub-omarchy # kernel, device trees, boot image stub
  linux-firmware linux-firmware-qcom ath12k-board-fallback
  mkinitcpio systemd-ukify limine limine-mkinitcpio-hook efibootmgr
  btrfs-progs dosfstools cryptsetup
  networkmanager sudo nano man-db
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
sed -n '2,13p' "$0" | sed 's/^# \{0,1\}/  /'
[[ $DRY_RUN == 1 ]] && say "" && say "  DRY RUN: nothing will be changed."
pause

# ── 2. Checks ──────────────────────────────────────────────────────────────────────────────────────────────────

step "2. Checks"
[[ $(uname -m) == aarch64 ]] || die "this installer is for aarch64 (ARM) computers; this one is $(uname -m)"
say "  aarch64: yes"
[[ -d /sys/firmware/efi ]] || die "not started in UEFI mode"
say "  UEFI: yes"
if ! curl -fsS -o /dev/null --max-time 10 https://pkgs.omarchy.org/; then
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
say "  The firmware calls it: ${FIRMWARE_NAME:- (no name)}"
MODEL=""
for file in "$here"/models/*/model.txt; do
  words=$(sed -n 's/^match: *//p' "$file")
  found=1
  for word in $words; do grep -qi -- "$word" <<<"$FIRMWARE_NAME" || found=0; done
  (( found )) && MODEL=$(basename "$(dirname "$file")")
done
say "  Laptops this installer has settings for:"
for file in "$here"/models/*/model.txt; do
  say "    $(basename "$(dirname "$file")")  $(sed -n 's/^name: *//p' "$file"), tested $(sed -n 's/^tested: *//p' "$file")"
done
say "  Support packages Omarchy publishes (any laptop):"
plan_pacman -Sl omarchy | awk '$2 ~ /-support$/ {sub(/-support$/, "", $2); print "    " $2}'
ask MODEL "Laptop (or none)" "${MODEL:-none}"
MODEL_PACKAGES=()
if [[ $MODEL != none ]]; then
  [[ -d $here/models/$MODEL ]] || die "no settings for $MODEL in models/ (Omarchy's packages alone can't boot it yet)"
  mapfile -t MODEL_PACKAGES < <(sed -e 's/#.*//' -e '/^\s*$/d' "$here/models/$MODEL/packages.txt" | awk '{print $1}')
else
  say "  No laptop settings: the system may not boot without its device tree and kernel options."
fi

# ── 5. Disk and accounts ───────────────────────────────────────────────────────────────────────────────────────

step "5. Disk and accounts"
BOOTED_FROM=$(findmnt -no SOURCE /run/archiso/bootmnt 2>/dev/null | xargs -r lsblk -no PKNAME 2>/dev/null || true)
say "  Disks (the USB stick this runs from is left out):"
lsblk -dno NAME,SIZE,MODEL,TRAN | grep -v -E "^(loop|zram|sr)" | grep -v -E "^${BOOTED_FROM:-none} " | sed 's/^/    /'
ask DISK_NAME "Disk to ERASE and install on" "nvme0n1"
DISK=/dev/$DISK_NAME
[[ -b $DISK ]] || die "$DISK is not a disk"
[[ $DISK_NAME == *[0-9] ]] && PART=${DISK}p || PART=$DISK
ask ENCRYPT "Encrypt the disk (asks a passphrase at every boot)" yes
ask NEW_HOSTNAME "Computer name" "arch"
ask NEW_USER "Your user name" "user"
ask TIMEZONE "Time zone" "$(timedatectl show -p Timezone --value 2>/dev/null || echo UTC)"
[[ -f /usr/share/zoneinfo/$TIMEZONE ]] || die "unknown time zone $TIMEZONE"

# ── 6. The plan ────────────────────────────────────────────────────────────────────────────────────────────────

step "6. The plan: every package, and where it comes from"
ALL=("${PACKAGES[@]}" "${MODEL_PACKAGES[@]}")
say "  repo/package version (with everything they need):"
plan_pacman -Sp --print-format '%r/%n %v' "${ALL[@]}" | sort | column -t | sed 's/^/    /'
total=$(plan_pacman -Sp --print-format '%n' "${ALL[@]}" | wc -l)
from_omarchy=$(plan_pacman -Sp --print-format '%r' "${ALL[@]}" | grep -c '^omarchy$' || true)
say "  $total packages: $from_omarchy from [omarchy], $((total - from_omarchy)) from Arch Linux ARM."
say ""
# Packages both have: Omarchy's build wins, because [omarchy] is listed first.
both=$(comm -12 <(plan_pacman -Sl omarchy | awk '{print $2}' | sort) <(plan_pacman -Sl core extra alarm | awk '{print $2}' | sort))
installing=$(plan_pacman -Sp --print-format '%n' "${ALL[@]}" | sort)
say "  In this install, Omarchy's build replaces Arch Linux ARM's for:"
comm -12 <(echo "$both") <(echo "$installing") | sed 's/^/    /'
say "  If you install them later, Omarchy's build is also used for $(wc -l <<<"$both") packages in all, such as:"
grep -v -- '-i18n-' <<<"$both" | comm -23 - <(echo "$installing") | paste -sd' ' | fold -s -w 100 | sed 's/^/    /'
say "    and $(grep -c -- '-i18n-' <<<"$both" || true) language packs (firefox-i18n-...)."
say ""
say "  Disk $DISK will be ERASED:"
say "    ${PART}1  2 GiB  EFI system partition (FAT32): Limine and the boot images"
say "    ${PART}2  rest   $([[ $ENCRYPT == yes ]] && echo 'LUKS2 encrypted, then ')btrfs: subvolumes @ (/), @home, @log, @pkg"
lsblk "$DISK" | sed 's/^/    now: /'
read -rp "  Type ERASE to erase $DISK and install: " answer
[[ $answer == ERASE ]] || die "stopped; nothing was changed"

# ── 7. Partition and format ────────────────────────────────────────────────────────────────────────────────────

step "7. Partition and format $DISK"
run wipefs --all "$DISK"
run sgdisk --zap-all --new=1:0:+2G --typecode=1:ef00 --change-name=1:EFI \
                      --new=2:0:0   --typecode=2:8300 --change-name=2:ROOT "$DISK"
run udevadm settle
run mkfs.fat -F 32 -n EFI "${PART}1"
ROOT_DEV=${PART}2
if [[ $ENCRYPT == yes ]]; then
  say "  Choose the disk passphrase (asked at every boot):"
  run cryptsetup luksFormat --type luks2 --label ROOT "${PART}2"
  run cryptsetup open --allow-discards --persistent "${PART}2" "$MAPPER"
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
run mount -o fmask=0077,dmask=0077 "${PART}1" "$TARGET/boot"

# ── 8. Boot settings, then the packages ────────────────────────────────────────────────────────────────────────

# These go in before the packages: installing the kernel runs Limine's hooks, which read them.
step "8. Boot settings"
if [[ $ENCRYPT == yes ]]; then
  ROOT_OPTIONS="cryptdevice=UUID=$(blkid -s UUID -o value "${PART}2" || echo DRY-RUN):$MAPPER:allow-discards root=/dev/mapper/$MAPPER"
else
  ROOT_OPTIONS="root=UUID=$(blkid -s UUID -o value "$ROOT_DEV" || echo DRY-RUN)"
fi
write() {   # write FILE: the text comes from stdin, and is shown before it's written
  local text; text=$(cat)
  say "  $1:"; sed 's/^/    | /' <<<"$text"
  [[ $DRY_RUN == 1 ]] || { install -d "$(dirname "$1")"; printf '%s\n' "$text" >"$1"; }
}
write "$TARGET/etc/limine-entry-tool.d/00-arch-minimal.conf" <<EOF
# Written by arch-minimal's install.sh.
TARGET_OS_NAME="Arch Linux"
ESP_PATH="/boot"
ENABLE_UKI=yes
CUSTOM_UKI_NAME="arch"
ENABLE_LIMINE_FALLBACK=yes
BOOT_ORDER="*, *fallback"
KERNEL_CMDLINE[default]+=" $ROOT_OPTIONS rootflags=subvol=@ rw rootfstype=btrfs"
EOF
if [[ $MODEL != none ]]; then
  say "  Laptop settings from models/$MODEL/etc:"
  (cd "$here/models/$MODEL/etc" && find . -type f | sed 's|^\.|    /etc|')
  run cp -rT "$here/models/$MODEL/etc" "$TARGET/etc"
fi
write "$TARGET/etc/hostname" <<<"$NEW_HOSTNAME"
write "$TARGET/etc/vconsole.conf" <<<"KEYMAP=us"
pause

step "9. Download and install the packages"
run pacstrap -C "$WORK/pacman.conf" -K "$TARGET" "${ALL[@]}"
write "$TARGET/etc/pacman.d/mirrorlist" <<<"Server = $MIRROR"
write "$TARGET/etc/pacman.conf" < <(sed "s|$WORK/mirrorlist|/etc/pacman.d/mirrorlist|" "$WORK/pacman.conf")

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
chroot_run systemctl enable NetworkManager systemd-timesyncd fstrim.timer
say "  Password for $NEW_USER (root stays locked; use sudo):"
chroot_run passwd "$NEW_USER"
chroot_run passwd -l root

step "11. Boot image and Limine"
chroot_run limine-mkinitcpio
run efibootmgr

# ── Done ───────────────────────────────────────────────────────────────────────────────────────────────────────

step "Done"
[[ $DRY_RUN == 1 ]] || cp "$LOG" "$TARGET/var/log/arch-minimal-install.log"
cat <<EOF
  Installed on $DISK. Take out the USB stick and restart.

  How updates work on this system, honestly:
    sudo pacman -Syu updates everything at once: [omarchy] ($CHANNEL), then Arch Linux ARM ($ARM_SOURCE).
    When both have a package, Omarchy's build is used (the list in step 6).
    Never update only some packages (pacman -Sy then -S one package): Arch doesn't support partial updates.
    The kernel is linux-omarchy. A kernel update rebuilds the boot image automatically (limine-mkinitcpio-hook).

  Your Wi-Fi: nmtui, or  nmcli device wifi connect NAME --ask
  This install's log: /var/log/arch-minimal-install.log
EOF
