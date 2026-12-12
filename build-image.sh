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
  dtc arch-install-scripts dosfstools btrfs-progs cryptsetup e2fsprogs efibootmgr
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
# pacman doesn't put --root in front of its hook folder, so without this the build would run this computer's own
# hooks from /etc/pacman.d/hooks on the image. Only the image's hooks run.
sed -i "s|^\[options\]|[options]\nHookDir = $ROOT/etc/pacman.d/hooks/|" "$BUILD/pacman.conf"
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
# The Apps & Helpers package the installer adds to the new system (tools/build-arch-apps.sh made it).
"$here/tools/build-arch-apps.sh" >/dev/null 2>"$here/build/arch-apps-build.log"
as_root install -Dm644 -t "$ROOT/root/arch-minimal/packages" "$here"/build/packages/arch-apps-*.pkg.tar.zst

step "Boot image"
# The device trees the boot image carries: Omarchy's live list (omarchy-iso builder/qualcomm/live-uki.sh). systemd-stub
# picks the one matching the laptop's firmware IDs; on a machine with none (a VM), it leaves the firmware's tables alone.
# -el2 variants share IDs with their base trees, so they're left out.
dtbs=()
shopt -s nullglob
q=$ROOT/boot/dtbs/linux-omarchy/qcom
for dtb in "$q"/x1*.dtb "$q"/hamoa*.dtb "$q"/purwa*.dtb "$q"/glymur*.dtb "$q"/mahua*.dtb "$q"/kalambo*.dtb \
           "$q"/sc8280xp*.dtb "$q"/sc8180x*.dtb "$q"/sdm850*.dtb "$q"/msm8998-{asus,hp,lenovo}*.dtb \
           "$q"/sc7180-{acer,apcsilmic,ecs,lenovo,samsung,tcl}*.dtb "$q"/sc7280-{hp,samsung}*.dtb; do
  [[ $dtb == *-el2.dtb ]] && continue
  dtbs+=("$dtb")
done
shopt -u nullglob
# The Zenbook A16's SSD freezes at PCIe Gen4 and the installer writes to it, so the stick carries its tree with the
# link capped at Gen3, made by the same script the installed system uses (models/asus-zenbook-a16).
a16=$q/glymur-asus-zenbook-a16-ux3607oa.dtb
if [[ -e $a16 ]]; then
  as_root install -m0755 "$here/models/asus-zenbook-a16/etc/kernel/zenbook-a16-ssd-gen3" "$ROOT/usr/local/bin/"
  arch-chroot -N "$ROOT" /usr/local/bin/zenbook-a16-ssd-gen3 "${a16#"$ROOT"}" /boot/arch-minimal-a16-ssd-gen3.dtb
  dtbs=("${dtbs[@]/#"$a16"/$ROOT/boot/arch-minimal-a16-ssd-gen3.dtb}")
fi
printf '%s\n' "${dtbs[@]#"$ROOT"}" | as_root tee "$ROOT/etc/arch-minimal-live-dtbs.list" >/dev/null

# Omarchy's Snapdragon early startup (files/qcom/README.md): on a Snapdragon laptop, start the processor that reports
# USB-C plug orientation before looking for the stick. It must be the last hook.
as_root install -Dm0644 "$here/files/qcom/qcom_early_startup.hook" "$ROOT/usr/lib/initcpio/hooks/qcom_early_startup"
as_root install -Dm0644 "$here/files/qcom/qcom_early_startup.install" "$ROOT/usr/lib/initcpio/install/qcom_early_startup"
as_root install -Dm0644 "$here/files/qcom/qcom-early-firmware.py" "$ROOT/usr/lib/initcpio/qcom-early-firmware.py"

# The live initramfs finds the root by its partition label on any USB, NVMe, SD or virtio disk: no autodetect.
# The Snapdragon modules are Omarchy's live list (omarchy-iso builder/archiso-aarch64-mkinitcpio.sh); "?" means
# optional, so a module this kernel doesn't have is skipped.
cat >"$BUILD/mkinitcpio-live.conf" <<'EOF'
MODULES=(usb_storage uas xhci_plat_hcd dwc3 dwc3-qcom nvme virtio_blk virtio_scsi virtio_pci sd_mod ext4
  gcc-x1e80100? tcsrcc-x1e80100? dispcc-x1e80100? gpucc-x1e80100?
  gcc-glymur? tcsrcc-glymur? dispcc-glymur? gpucc-glymur? pinctrl-glymur? qnoc-glymur? thunderbolt?
  pinctrl-x1e80100? qnoc-x1e80100? qcom-rpmh-regulator? fixed? spmi-pmic-arb?
  qcom-spmi-pmic? pinctrl-spmi-gpio? gpio-shared-proxy? reset-gpio?
  qcom_hwspinlock? smem? smp2p? socinfo? llcc-qcom? qcom_aoss? icc-bwmon?
  qcom-cpucp-mbox? nvmem_qfprom? nvmem_qcom-spmi-sdam? qcom-pon? rtc-pm8xxx?
  qcom_tsens? qcom-spmi-temp-alarm? i2c-qcom-geni? i2c-hid-of?
  phy-qcom-qmp-pcie? phy-qcom-qmp-combo? phy-qcom-eusb2-repeater? phy-nxp-ptn3222?
  phy-qcom-qmp-usb? phy-qcom-m31-eusb2? phy-snps-eusb2? phy-qcom-edp? ps883x? pmic_glink?
  dwc3-qcom-legacy? pmic_glink_altmode? pci-pwrctrl-pwrseq? pwrseq-qcom-wcn? pwrseq-pcie-m2? gpio-sbu-mux?)
HOOKS=(base udev modconf kms keyboard block filesystems qcom_early_startup)
COMPRESSION=zstd
COMPRESSION_OPTIONS=(-T0 -19)
EOF
as_root cp "$BUILD/mkinitcpio-live.conf" "$ROOT/etc/mkinitcpio-live.conf"
kver=$(basename "$(ls -d "$ROOT"/usr/lib/modules/*/ | head -1)")
arch-chroot -N "$ROOT" env OMARCHY_QCOM_DTBS_FILE=/etc/arch-minimal-live-dtbs.list \
  mkinitcpio -c /etc/mkinitcpio-live.conf -k "$kver" -g /boot/initramfs-live.img
kernel=$ROOT/boot/vmlinuz-linux-omarchy
[[ -s $ROOT/usr/lib/modules/$kver/vmlinuz.efi ]] && kernel=$ROOT/usr/lib/modules/$kver/vmlinuz.efi

# Boot options: Omarchy's for its Snapdragon live entry (omarchy-iso configs/grub/grub.cfg). The firmware driver
# qcom_q6v5_pas stays off for automatic loading; the early-startup hook loads it itself at the right moment, and
# omarchy.qcom_early=1 turns that hook on. systemd.gpt_auto=0: the live system never mounts an EFI partition on its
# own, so it can't write to Windows' one. (systemd-stub refreshes loader/random-seed on the first EFI partition of
# the disk it booted from: the stick's.)
cmdline="root=PARTLABEL=ARCHMIN_LIVE rw systemd.gpt_auto=0 clk_ignore_unused pd_ignore_unused arm64.nopauth"
cmdline+=" modprobe.blacklist=qcom_q6v5_pas omarchy.qcom_early=1 console=tty0 console=ttyAMA0,115200"
say "  $(basename "$kernel"), live initramfs, ${#dtbs[@]} device trees"
ukify build --linux="$kernel" --initrd="$ROOT/boot/initramfs-live.img" \
  --stub="$ROOT/usr/lib/systemd-stub-omarchy/linuxaa64.efi.stub" --hwids="$ROOT/usr/lib/systemd/boot/hwids/aa64" \
  "${dtbs[@]/#/--devicetree-auto=}" --cmdline="$cmdline" \
  --os-release="@$ROOT/etc/os-release" --output="$BUILD/BOOTAA64.EFI"
n=$(ukify inspect "$BUILD/BOOTAA64.EFI" | grep -c '^\.dtbauto:' || true)
(( n == ${#dtbs[@]} )) || die "the boot image has $n device trees, expected ${#dtbs[@]}"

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
