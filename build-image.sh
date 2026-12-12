#!/bin/bash
# Build the live USB image: a small Arch Linux ARM that starts install.sh. Runs as a normal user, no root or
# containers: packages go into a folder through pacstrap's unshare mode, and the disk image is put together from
# plain files.
#
#   bash build-image.sh [stable|rc]     writes build/arch-minimal-<date>.img
#
# Write the image to a USB stick with any image writer (dd, GNOME Disks, balenaEtcher). It's a GPT disk with two
# partitions:
#   ARCHMIN_EFI   FAT32, 512 MiB: one boot image, EFI/BOOT/BOOTAA64.EFI (kernel, initramfs, every laptop's device tree)
#   ARCHMIN_LIVE  ext4: the live system, with this repo in /root/arch-minimal
#
# systemd.gpt_auto=0: the live system never mounts an EFI partition on its own, so it can't write to Windows' one.
# (systemd-stub refreshes loader/random-seed on the first EFI partition of the disk it booted from: the stick's.)
# The boot image carries a device tree for each Snapdragon laptop linux-omarchy supports; systemd-stub picks the one
# matching the laptop's firmware IDs, and on anything else (a VM) leaves the firmware's own tables alone.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
CHANNEL=${1:-stable}
BUILD=$here/build
ROOT=$BUILD/root
IMAGE=$BUILD/arch-minimal-$(date +%Y%m%d).img
ESP_MIB=512

# The live system: enough to connect, partition, encrypt and pacstrap, nothing more.
PACKAGES=(
  base archlinuxarm-keyring omarchy-keyring
  linux-omarchy linux-omarchy-dtbs systemd-stub-omarchy systemd-ukify mkinitcpio
  linux-firmware linux-firmware-qcom ath12k-board-fallback
  arch-install-scripts dosfstools btrfs-progs cryptsetup e2fsprogs efibootmgr
  networkmanager iw curl less nano
)

say()  { printf '%s\n' "$*"; }
step() { printf '\n\033[1m━━ %s\033[0m\n' "$*"; }
die()  { printf 'build-image.sh: %s\n' "$*" >&2; exit 1; }
# Runs a command as root inside a user namespace: files it makes belong to root in the image.
as_root() { unshare --map-auto --map-root-user "$@"; }

[[ $(uname -m) == aarch64 ]] || die "build on an aarch64 machine"
for tool in pacstrap arch-chroot ukify sfdisk mkfs.fat mcopy mkfs.ext4 unshare; do
  command -v $tool >/dev/null || die "$tool is missing"
done

step "Package sources ($CHANNEL)"
mkdir -p "$BUILD"
case $CHANNEL in
  stable) MIRROR='https://arm-stable-mirror.omarchy.org/$arch/$repo' ;;
  rc)     MIRROR='https://arm-rc-mirror.omarchy.org/$arch/$repo' ;;
  *) die "channel must be stable or rc" ;;
esac
say "Server = $MIRROR" >"$BUILD/mirrorlist"
# pacman's download sandbox needs real root, so the build turns it off; the installed system keeps it.
sed -e "s|@CHANNEL@|$CHANNEL|" -e "s|@MIRRORLIST@|$BUILD/mirrorlist|" -e '/^DownloadUser/d' \
    -e 's/^\[options\]/[options]\nDisableSandbox/' "$here/pacman.conf" >"$BUILD/pacman.conf"
grep -E '^\[|^Server|^Include' "$BUILD/pacman.conf" | sed 's/^/  /'

step "Install the live system into $ROOT"
if [[ -d $ROOT ]]; then
  as_root rm -rf "$ROOT"
fi
mkdir -p "$ROOT"
pacstrap -N -C "$BUILD/pacman.conf" -K "$ROOT" "${PACKAGES[@]}"

step "Live settings"
as_root sh -s "$ROOT" "$CHANNEL" "$MIRROR" <<'EOF'
set -eu
root=$1
echo arch-minimal >"$root/etc/hostname"
echo "Server = $3" >"$root/etc/pacman.d/mirrorlist"
echo LANG=C.UTF-8 >"$root/etc/locale.conf"
# Root logs in without a password on the screen and the serial port, and is greeted by the installer.
for unit in getty@tty1 serial-getty@ttyAMA0; do
  mkdir -p "$root/etc/systemd/system/$unit.service.d"
  printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin root --noclear %%I $TERM\n' \
    >"$root/etc/systemd/system/$unit.service.d/autologin.conf"
done
passwd_file=$root/etc/shadow
sed -i 's/^root:[^:]*:/root::/' "$passwd_file"
ln -sf /usr/lib/systemd/system/NetworkManager.service "$root/etc/systemd/system/multi-user.target.wants/NetworkManager.service"
cat >"$root/root/.bash_profile" <<'PROFILE'
cat <<'WELCOME'

  arch-minimal live system

  This installs a minimal Arch Linux ARM into the unallocated space of a disk. It never changes, moves or
  formats an existing partition, and stops if there isn't enough unallocated space.

  The installer is one script you can read first:  less /root/arch-minimal/install.sh

  Connect to Wi-Fi if you need to:  nmtui
  Start the installer:              bash /root/arch-minimal/install.sh
  Try it without changing anything: DRY_RUN=1 bash /root/arch-minimal/install.sh

WELCOME
PROFILE
EOF
as_root mkdir -p "$ROOT/root/arch-minimal"
tar -C "$here" --exclude=./build --exclude=./.git -cf - . | as_root tar -C "$ROOT/root/arch-minimal" -xf -

step "Boot image"
# The live initramfs finds the root by its partition label on any USB, NVMe, SD or virtio disk: no autodetect.
cat >"$BUILD/mkinitcpio-live.conf" <<'EOF'
MODULES=(usb_storage uas xhci_plat_hcd dwc3 dwc3-qcom nvme virtio_blk virtio_scsi virtio_pci sd_mod ext4)
HOOKS=(base udev modconf kms keyboard block filesystems)
COMPRESSION=zstd
EOF
as_root cp "$BUILD/mkinitcpio-live.conf" "$ROOT/etc/mkinitcpio-live.conf"
kver=$(basename "$(ls -d "$ROOT"/usr/lib/modules/*/ | head -1)")
arch-chroot -N "$ROOT" mkinitcpio -c /etc/mkinitcpio-live.conf -k "$kver" -g /boot/initramfs-live.img
kernel=$ROOT/boot/vmlinuz-linux-omarchy
[[ -s $ROOT/usr/lib/modules/$kver/vmlinuz.efi ]] && kernel=$ROOT/usr/lib/modules/$kver/vmlinuz.efi
dtbs=()
shopt -s nullglob
for dtb in "$ROOT"/boot/dtbs/linux-omarchy/qcom/{x1,hamoa,purwa,glymur,mahua,kalambo,sc8280xp}*.dtb; do
  [[ $dtb == *-el2.dtb ]] && continue
  dtbs+=("--devicetree-auto=$dtb")
done
shopt -u nullglob
say "  $(basename "$kernel"), live initramfs, ${#dtbs[@]} device trees"
ukify build --linux="$kernel" --initrd="$ROOT/boot/initramfs-live.img" \
  --stub="$ROOT/usr/lib/systemd-stub-omarchy/linuxaa64.efi.stub" --hwids="$ROOT/usr/lib/systemd/boot/hwids/aa64" \
  "${dtbs[@]}" --cmdline="root=PARTLABEL=ARCHMIN_LIVE rw systemd.gpt_auto=0 console=tty0 console=ttyAMA0,115200" \
  --os-release="@$ROOT/etc/os-release" --output="$BUILD/BOOTAA64.EFI"

step "Disk image $IMAGE"
used_mib=$(( $(du -sm "$ROOT" | cut -f1) ))
live_mib=$(( used_mib + used_mib / 4 + 512 ))
rm -f "$BUILD/esp.img" "$BUILD/live.img" "$IMAGE"
mkfs.fat -F 32 -n ARCHMIN_EFI -C "$BUILD/esp.img" $(( ESP_MIB * 1024 ))
mmd -i "$BUILD/esp.img" ::/EFI ::/EFI/BOOT
mcopy -i "$BUILD/esp.img" "$BUILD/BOOTAA64.EFI" ::/EFI/BOOT/BOOTAA64.EFI
as_root mkfs.ext4 -q -L ARCHMIN_LIVE -d "$ROOT" "$BUILD/live.img" "${live_mib}M"
truncate -s $(( (1 + ESP_MIB + live_mib + 1) * 1024 * 1024 )) "$IMAGE"
sfdisk -q "$IMAGE" <<EOF
label: gpt
start=1MiB, size=${ESP_MIB}MiB, type=U, name=ARCHMIN_EFI
start=$(( 1 + ESP_MIB ))MiB, size=${live_mib}MiB, type=L, name=ARCHMIN_LIVE
EOF
dd if="$BUILD/esp.img" of="$IMAGE" bs=1M seek=1 conv=notrunc,sparse status=none
dd if="$BUILD/live.img" of="$IMAGE" bs=1M seek=$(( 1 + ESP_MIB )) conv=notrunc,sparse status=none
rm -f "$BUILD/esp.img" "$BUILD/live.img"
(cd "$BUILD" && sha256sum "$(basename "$IMAGE")" >"$(basename "$IMAGE").sha256")
sfdisk -l "$IMAGE" | sed 's/^/  /'
say "  $(du -h --apparent-size "$IMAGE" | cut -f1), sha256 in $(basename "$IMAGE").sha256"
