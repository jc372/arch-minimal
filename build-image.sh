#!/bin/bash
# Build the live USB image: a small Arch Linux ARM that starts install.sh. Runs as a normal user, no root or
# containers: packages go into a folder through pacstrap's unshare mode, and the disk image is put together from
# plain files.
#
#   bash build-image.sh [stable|rc]            writes build/bootaarch-<date>.iso (private build, NOT cleared for
#                                              redistribution: firmware approval is only warned about)
#   bash build-image.sh [stable|rc] --repack   the same, reusing build/root: this repo's files, Jigs and the
#                                              boot image are put in again, and missing packages added
#   bash build-image.sh [stable|rc] --release  a public release: fails unless every staged OEM firmware package is
#                                              approved in compliance/approved-firmware.tsv, every copyleft package
#                                              has a reachable corresponding-source entry, and the ISO passes
#                                              tools/compliance-check.sh. Assembles build/compliance/ (manifest,
#                                              licenses, source inventory, third-party notices) and ships it in the
#                                              ISO under /usr/share/bootaarch/compliance; a dated copy stays beside
#                                              the ISO for upload with the release.
#
# One ISO for both uses, as Arch's own: a virtual machine starts it from its CD drive (Virtual Machine Manager's
# "Local install media"), and written to a USB stick with any image writer (dd, GNOME Disks, balenaEtcher) it starts
# from the stick. Inside:
#   arch/aarch64/airootfs.sfs   the live system (squashfs), with this repo in /root/bootaarch; Arch's archiso
#                               initramfs hook finds it by the ISO's label and runs it with its changes in memory.
#                               It carries every Snapdragon laptop's own firmware (tools/model-firmware.sh)
#   arch/aarch64/qcom-firmware  each laptop's ADSP firmware, which the boot image copies before it looks for the
#                               stick, so USB-C works on X1 laptops (files/qcom/README.md)
#   EFI/BOOT/BOOTAA64.EFI       one boot image (kernel, initramfs, every laptop's device tree), in an EFI partition
#                               appended to the ISO: the firmware starts it from the CD's El Torito entry or the stick's
#                               partition table
#
# systemd.gpt_auto=0: the live system never mounts an EFI partition on its own, so it can't write to Windows' one.
# (systemd-stub refreshes loader/random-seed on the first EFI partition of the disk it booted from: the stick's.)
# The boot image carries a device tree for each Snapdragon laptop linux-omarchy supports; systemd-stub picks the one
# matching the laptop's firmware IDs, and on anything else (a VM) leaves the firmware's own tables alone.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
CHANNEL=stable REPACK=no RELEASE=no
for argument in "$@"; do
  case $argument in
    --repack) REPACK=yes ;;
    --release) RELEASE=yes ;;
    *) CHANNEL=$argument ;;
  esac
done
# tools/model-firmware.sh reads this: a public release may only stage approved OEM firmware packages.
[[ $RELEASE == yes ]] && export BOOTAARCH_RELEASE=1
BUILD=$here/build
ROOT=$BUILD/root
IMAGE=$BUILD/bootaarch-$(date +%Y%m%d).iso
# The ISO's volume label, which the boot options name so the live system finds its own ISO: unique per build day.
LABEL=BOOTAARCH_$(date +%Y%m%d)

# The live system: enough to connect, partition, encrypt and pacstrap, nothing more.
PACKAGES=(
  base archlinuxarm-keyring omarchy-keyring
  linux-omarchy linux-omarchy-dtbs systemd-stub-omarchy systemd-ukify mkinitcpio
  linux-firmware linux-firmware-qcom ath12k-board-fallback
  dtc arch-install-scripts dosfstools btrfs-progs cryptsetup e2fsprogs efibootmgr
  networkmanager iw curl less nano 7zip
  mkinitcpio-archiso squashfs-tools
)

say()  { printf '%s\n' "$*"; }
step() { printf '\n\033[1m━━ %s\033[0m\n' "$*"; }
die()  { printf 'build-image.sh: %s\n' "$*" >&2; exit 1; }
# Runs a command as root inside a user namespace: files it makes belong to root in the image.
as_root() { unshare --map-auto --map-root-user "$@"; }
# pacstrap -M everywhere: without it, pacstrap copies the build computer's own /etc/pacman.d/mirrorlist into the live
# system, over the one written below (until 2026-12-16 every ISO carried its builder's mirror).
# pacstrap -N exits 0 even when pacman fails (arch-install-scripts 31: the failure ends a process inside unshare and
# pacstrap's own last command is an rm), which once left the graphical installer out of an ISO. So check the result.
live_has() {
  local missing
  missing=$(pacman --dbpath "$ROOT/var/lib/pacman" -T "$@") ||
    die "the live system lacks $(echo $missing): pacstrap failed above"
}

# Redistribution compliance material for this image, assembled from the finished live system (see
# tools/compliance-check.sh for what is checked and docs/compliance.md for the process).
assemble_compliance() {
  local dir=$BUILD/compliance
  rm -rf "$dir"
  mkdir -p "$dir/licenses"
  # Installed packages and their declared licenses, read from the image's own pacman database.
  pacman --dbpath "$ROOT/var/lib/pacman" -Q >"$dir/package-manifest.txt"
  pacman --dbpath "$ROOT/var/lib/pacman" -Qi | awk -v OFS='\t' '
    function flush() { if (name != "") print name, ver, lic; name = ""; ver = ""; lic = "" }
    /^Name *:/     { name = $0; sub(/^Name *: */, "", name) }
    /^Version *:/  { ver = $0;  sub(/^Version *: */, "", ver) }
    /^Licen[cs]es? *:/ { lic = $0; sub(/^Licen[cs]es? *: */, "", lic) }
    /^$/           { flush() }
    END            { flush() }' >"$dir/licenses/packages.tsv"
  [[ -d $ROOT/usr/share/licenses ]] && {
    mkdir -p "$dir/licenses/system"
    cp -a "$ROOT/usr/share/licenses/." "$dir/licenses/system/"
  }
  [[ -d $ROOT/usr/share/bootaarch/firmware-licenses ]] && {
    mkdir -p "$dir/licenses/firmware"
    cp -a "$ROOT/usr/share/bootaarch/firmware-licenses/." "$dir/licenses/firmware/"
  }
  cp "$ROOT/usr/share/bootaarch/firmware-inventory.tsv" "$dir/firmware-inventory.tsv"
  cp "$here/compliance/approved-firmware.tsv" "$dir/approved-firmware.tsv"
  # Corresponding-source locations for every package whose declared license is copyleft. A package with no entry
  # (or a PENDING entry) stays visible as PENDING so the release gate names it.
  awk -F'\t' -v OFS='\t' '
    BEGIN { cp = "(^|[,[:space:]])(A?GPL|LGPL|MPL|CDDL|EPL|EUPL|OSL)"; print "# pkgname\tpkgver\tlicense\tsource_url\tmatched" }
    NR == FNR {
      if ($0 ~ /^#/ || NF < 3) next
      if ($2 == "*") star[$1] = $3; else src[$1 SUBSEP $2] = $3
      next
    }
    {
      name = $1; ver = $2; lic = $3
      if (lic ~ cp) {
        if ((name SUBSEP ver) in src)   { print name, ver, lic, src[name SUBSEP ver], "matched=yes" }
        else if (name in star)          { print name, ver, lic, star[name], "matched=yes" }
        else                            { print name, ver, lic, "PENDING", "matched=no" }
      }
    }' "$here/compliance/source-inventory.tsv" "$dir/licenses/packages.tsv" >"$dir/SOURCE_INVENTORY.tsv"
  # The notices document shipped in the image: the repo's policy text plus this build's package and firmware lists.
  {
    cat "$here/THIRD_PARTY_NOTICES.md"
    printf '\n## Installed packages and their declared licenses\n\n'
    awk -F'\t' '{ printf "- %s %s — %s\n", $1, $2, ($3 == "" ? "(no license field)" : $3) }' \
      "$dir/licenses/packages.tsv"
    printf '\n## Bundled OEM firmware packages\n\n'
    awk -F'\t' 'NR > 1 { printf "- %s %s (sha256 %s; license %s; source %s)\n", $1, $2, $3, $5, $4 }' \
      "$dir/firmware-inventory.tsv"
  } >"$dir/THIRD_PARTY_NOTICES.txt"
  # Ship the same material inside the live system, so it travels with the ISO.
  as_root rm -rf "$ROOT/usr/share/bootaarch/compliance"
  as_root mkdir -p "$ROOT/usr/share/bootaarch/compliance"
  as_root cp -a "$dir/." "$ROOT/usr/share/bootaarch/compliance/"
  say "  $(wc -l <"$dir/package-manifest.txt") packages, $(find "$dir/licenses" -type f | wc -l) license files, $(wc -l <"$dir/SOURCE_INVENTORY.tsv") copyleft source entries"
}

[[ $(uname -m) == aarch64 ]] || die "build on an aarch64 machine"
for tool in pacstrap arch-chroot ukify mkfs.fat mcopy xorriso unshare; do
  command -v $tool >/dev/null || die "$tool is missing"
done

step "Package sources ($CHANNEL)"
mkdir -p "$BUILD"
[[ $CHANNEL == stable || $CHANNEL == rc ]] || die "channel must be stable or rc"
# Arch Linux ARM from its own mirrors (plain HTTP; pacman checks every package's signature). Only what it doesn't
# package (the kernel, laptop firmware) comes from Omarchy's repo, [omarchy] in pacman.conf.
MIRROR='http://mirror.archlinuxarm.org/$arch/$repo'
say "Server = $MIRROR" >"$BUILD/mirrorlist"
# pacman's download sandbox needs real root, so the build turns it off; the installed system keeps it.
sed -e "s|@CHANNEL@|$CHANNEL|" -e "s|@MIRRORLIST@|$BUILD/mirrorlist|" -e '/^DownloadUser/d' \
    -e 's/^\[options\]/[options]\nDisableSandbox/' "$here/pacman.conf" >"$BUILD/pacman.conf"
# pacman doesn't put --root in front of its hook folder, so without this the build would run this computer's own
# hooks from /etc/pacman.d/hooks on the image. Only the image's hooks run.
sed -i "s|^\[options\]|[options]\nHookDir = $ROOT/etc/pacman.d/hooks/|" "$BUILD/pacman.conf"
grep -E '^\[|^Server|^Include' "$BUILD/pacman.conf" | sed 's/^/  /'

if [[ $REPACK == yes && -d $ROOT/usr ]]; then
  step "Reuse the live system in $ROOT, adding any package it lacks"
  pacstrap -N -M -C "$BUILD/pacman.conf" "$ROOT" --needed "${PACKAGES[@]}"
  live_has "${PACKAGES[@]}"
else
  step "Install the live system into $ROOT"
  if [[ -d $ROOT ]]; then
    as_root rm -rf "$ROOT"
  fi
  mkdir -p "$ROOT"
  pacstrap -N -M -C "$BUILD/pacman.conf" -K "$ROOT" "${PACKAGES[@]}"
  live_has "${PACKAGES[@]}"
fi

step "Every Snapdragon laptop's own firmware"
# From [omarchy]'s per-laptop packages, in a folder of its own, so the stick works on any laptop Omarchy supports
# (tools/model-firmware.sh says how each laptop gets only its own files).
"$here/tools/model-firmware.sh" stage "$ROOT" "$BUILD/pacman.conf" "$here/build/model-firmware-cache"
as_root install -Dm0755 -t "$ROOT/usr/lib/bootaarch" "$here/files/live/bootaarch-model-files" \
  "$here/files/live/bootaarch-wifi-board" "$here/files/live/bootaarch-set-clock"
as_root install -Dm0644 -t "$ROOT/usr/lib/systemd/system" "$here/files/live/bootaarch-model-files.service" \
  "$here/files/live/bootaarch-wifi-board@.service"
as_root install -Dm0644 -t "$ROOT/usr/lib/udev/rules.d" "$here/files/live/90-bootaarch-wifi-board.rules"
as_root mkdir -p "$ROOT/etc/systemd/system/sysinit.target.wants"
as_root ln -sf /usr/lib/systemd/system/bootaarch-model-files.service \
  "$ROOT/etc/systemd/system/sysinit.target.wants/bootaarch-model-files.service"

step "Live settings"
as_root sh -s "$ROOT" "$CHANNEL" "$MIRROR" <<'EOF'
set -eu
root=$1
echo bootaarch >"$root/etc/hostname"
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
# The clock: the hardware clock reads 1970 here, so systemd starts from /usr/lib/clock-epoch's date (this build's, not
# systemd's own older one) and systemd-timesyncd sets it once the network is up (bootaarch-set-clock helps it along).
touch "$root/usr/lib/clock-epoch"
# DNS through systemd-resolved: the network's own servers, and only when it gives none, resolved's built-in fallbacks
# (Quad9, Cloudflare 1.1.1.1, Google). Arch's rule links /etc/resolv.conf to resolved's only where no file is; this
# copy of it (L+!) replaces the file at each boot of the live system, so NetworkManager hands its DNS to resolved.
mkdir -p "$root/etc/systemd/system/sysinit.target.wants" "$root/etc/tmpfiles.d"
for unit in systemd-timesyncd systemd-resolved; do
  ln -sf "/usr/lib/systemd/system/$unit.service" "$root/etc/systemd/system/sysinit.target.wants/$unit.service"
done
ln -sf /usr/lib/systemd/system/systemd-timesyncd.service "$root/etc/systemd/system/dbus-org.freedesktop.timesync1.service"
ln -sf /usr/lib/systemd/system/systemd-resolved.service "$root/etc/systemd/system/dbus-org.freedesktop.resolve1.service"
sed 's|^L! /etc/resolv.conf |L+! /etc/resolv.conf |' "$root/usr/lib/tmpfiles.d/systemd-resolve.conf" \
  >"$root/etc/tmpfiles.d/systemd-resolve.conf"
grep -q '^L+! /etc/resolv.conf ' "$root/etc/tmpfiles.d/systemd-resolve.conf"
cat >"$root/root/.bash_profile" <<'PROFILE'
# On the screen (tty1) the graphical installer starts by itself. Leaving it for the text installer (exit status 3),
# or a screen it can't draw on, lands here with the text below. The serial console always gets the text.
if [[ $(tty) == /dev/tty1 && -z ${ARCHMIN_GUI_TRIED:-} ]] && command -v bootaarch-installer >/dev/null; then
  export ARCHMIN_GUI_TRIED=1
  bootaarch-installer
  status=$?
  clear
  (( status == 3 )) || echo "  The graphical installer stopped (exit status $status). The text installer does the same:"
fi
cat <<'WELCOME'

  bootaarch live system

  This installs a minimal Arch Linux ARM into the unallocated space of a disk. It never changes, moves or
  formats an existing partition, and stops if there isn't enough unallocated space.

  The installer is one script you can read first:  less /root/bootaarch/install.sh
  The window for it, again:                       bootaarch-installer

  Connect to Wi-Fi if you need to:  nmtui
  Start the installer:              bash /root/bootaarch/install.sh
  Try it without changing anything: DRY_RUN=1 bash /root/bootaarch/install.sh

WELCOME
PROFILE
EOF
# The live system's own name (the console's banner, and the boot image's os-release, which ukify takes from here):
# bootaarch, as install.sh gives the installed system.
as_root sh -c 'rm -f "$1/etc/os-release" && install -m644 "$2" "$1/etc/os-release"' _ "$ROOT" "$here/files/os-release"
as_root rm -rf "$ROOT/root/bootaarch"
as_root mkdir -p "$ROOT/root/bootaarch"
tar -C "$here" --exclude=./build --exclude=./.git --exclude=./gui/packaging/src --exclude=./gui/packaging/pkg -cf - . | as_root tar -C "$ROOT/root/bootaarch" -xf -
# The graphical installer, a window in front of install.sh (gui/), into the live system itself.
"$here/tools/build-installer-gui.sh" >/dev/null 2>"$here/build/installer-gui-build.log"
# Not --needed: a rebuilt package must replace the one a reused live system already has.
installer_pkg=$(echo "$here"/build/packages/bootaarch-installer-*.pkg.tar.zst)
pacstrap -N -M -C "$BUILD/pacman.conf" -U "$ROOT" "$installer_pkg"
# The very build just made, with its dependencies (the live system is reused, so an older one could be there).
live_has "$(pacman -Qp "$installer_pkg" | tr ' ' =)" qt6-declarative inter-font
# The Jigs package the installer adds to the new system (tools/build-jigs.sh made it).
"$here/tools/build-jigs.sh" >/dev/null 2>"$here/build/jigs-build.log"
as_root install -Dm644 -t "$ROOT/root/bootaarch/packages" "$here"/build/packages/jigs-*.pkg.tar.zst

step "Redistribution compliance"
assemble_compliance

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
  arch-chroot -N "$ROOT" /usr/local/bin/zenbook-a16-ssd-gen3 "${a16#"$ROOT"}" /boot/bootaarch-a16-ssd-gen3.dtb
  dtbs=("${dtbs[@]/#"$a16"/$ROOT/boot/bootaarch-a16-ssd-gen3.dtb}")
fi
# Use the same Vivobook S15 audio overlay as the installed system.
s15=$q/x1p42100-asus-vivobook-s15.dtb
if [[ -e $s15 ]]; then
  arch-chroot -N "$ROOT" /bin/bash /root/bootaarch/files/vivobook-s15-audio/apply \
    "${s15#"$ROOT"}" /boot/bootaarch-vivobook-s15-audio.dtb
  dtbs=("${dtbs[@]/#"$s15"/$ROOT/boot/bootaarch-vivobook-s15-audio.dtb}")
fi
printf '%s\n' "${dtbs[@]#"$ROOT"}" | as_root tee "$ROOT/etc/bootaarch-live-dtbs.list" >/dev/null

# Omarchy's Snapdragon early startup (files/qcom/README.md): on a Snapdragon laptop, start the processor that reports
# USB-C plug orientation before looking for the stick. It must be the last hook.
as_root install -Dm0644 "$here/files/qcom/qcom_early_startup.hook" "$ROOT/usr/lib/initcpio/hooks/qcom_early_startup"
as_root install -Dm0644 "$here/files/qcom/qcom_early_startup.install" "$ROOT/usr/lib/initcpio/install/qcom_early_startup"
as_root install -Dm0644 "$here/files/qcom/qcom-early-firmware.py" "$ROOT/usr/lib/initcpio/qcom-early-firmware.py"

# The live initramfs finds the ISO by its label on a CD drive or any USB, NVMe, SD or virtio disk (archiso hook):
# no autodetect. sr_mod, isofs, squashfs, overlay and loop are what the ISO and its live system need.
# The Snapdragon modules are Omarchy's live list (omarchy-iso builder/archiso-aarch64-mkinitcpio.sh); "?" means
# optional, so a module this kernel doesn't have is skipped.
cat >"$BUILD/mkinitcpio-live.conf" <<'EOF'
MODULES=(usb_storage uas xhci_plat_hcd dwc3 dwc3-qcom nvme virtio_blk virtio_scsi virtio_pci sd_mod ext4
  sr_mod isofs squashfs overlay loop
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
HOOKS=(base udev modconf kms keyboard block filesystems archiso qcom_early_startup)
COMPRESSION=zstd
COMPRESSION_OPTIONS=(-T0 -19)
EOF
as_root cp "$BUILD/mkinitcpio-live.conf" "$ROOT/etc/mkinitcpio-live.conf"
kver=$(basename "$(ls -d "$ROOT"/usr/lib/modules/*/ | head -1)")
arch-chroot -N "$ROOT" env OMARCHY_QCOM_DTBS_FILE=/etc/bootaarch-live-dtbs.list \
  mkinitcpio -c /etc/mkinitcpio-live.conf -k "$kver" -g /boot/initramfs-live.img
kernel=$ROOT/boot/vmlinuz-linux-omarchy
[[ -s $ROOT/usr/lib/modules/$kver/vmlinuz.efi ]] && kernel=$ROOT/usr/lib/modules/$kver/vmlinuz.efi

# Boot options: Omarchy's for its Snapdragon live entry (omarchy-iso configs/grub/grub.cfg). The firmware driver
# qcom_q6v5_pas stays off for automatic loading; the early-startup hook loads it itself at the right moment, and
# omarchy.qcom_early=1 turns that hook on. systemd.gpt_auto=0: the live system never mounts an EFI partition on its
# own, so it can't write to Windows' one. (systemd-stub refreshes loader/random-seed on the first EFI partition of
# the disk it booted from: the stick's.)
# archiso: the live system is the ISO labelled $LABEL; its changes stay in memory (up to 1 GiB, used as needed), and
# it isn't copied to memory first (it's large).
cmdline="archisobasedir=arch archisolabel=$LABEL copytoram=n cow_spacesize=1G"
# consoleblank: the text console goes black after 5 minutes without a key press (an OLED panel mustn't show the same
# picture for long; the graphical installer has its own idle screen).
cmdline+=" systemd.gpt_auto=0 clk_ignore_unused pd_ignore_unused arm64.nopauth consoleblank=300"
# iommu.passthrough=0: linux-omarchy defaults to IOMMU passthrough, and on Snapdragon the USB and PCIe controllers
# then can't reach memory: a Vivobook S15's USB-A ports never found the stick ("Error while assigning device slot ID:
# Command Aborted", 2026-12-13). Omarchy's stick and the installed system (install.sh) set the same.
cmdline+=" iommu.passthrough=0 systemd.tpm2_wait=0"
# loglevel=4: the screen shows the kernel's errors (what a photo of a failed boot needs), not its hundreds of info
# lines, so the boot's own messages ("Starting the laptop's USB-C and audio processor ...") stay readable.
cmdline+=" loglevel=4"
cmdline+=" modprobe.blacklist=qcom_q6v5_pas omarchy.qcom_early=1 console=tty0 console=ttyAMA0,115200"
# Every laptop's own firmware (tools/model-firmware.sh): the kernel looks there too.
cmdline+=" firmware_class.path=/usr/lib/bootaarch/firmware"
say "  $(basename "$kernel"), live initramfs, ${#dtbs[@]} device trees"
ukify build --linux="$kernel" --initrd="$ROOT/boot/initramfs-live.img" \
  --stub="$ROOT/usr/lib/systemd-stub-omarchy/linuxaa64.efi.stub" --hwids="$ROOT/usr/lib/systemd/boot/hwids/aa64" \
  "${dtbs[@]/#/--devicetree-auto=}" --cmdline="$cmdline" \
  --os-release="@$ROOT/etc/os-release" --output="$BUILD/BOOTAA64.EFI"
n=$(ukify inspect "$BUILD/BOOTAA64.EFI" | grep -c '^\.dtbauto:' || true)
(( n == ${#dtbs[@]} )) || die "the boot image has $n device trees, expected ${#dtbs[@]}"

step "ISO $IMAGE"
ISO=$BUILD/iso
rm -rf "$ISO" "$BUILD/efiboot.img"
mkdir -p "$ISO/arch/aarch64" "$ISO/EFI/BOOT"
# The live system, compressed; its boot folder's initramfs is already in the boot image. mksquashfs comes from the
# live system itself (squashfs-tools), so building needs no package on this computer beyond those checked above.
mksquashfs=(mksquashfs)
command -v mksquashfs >/dev/null || mksquashfs=("$ROOT/usr/lib/ld-linux-aarch64.so.1" --library-path "$ROOT/usr/lib" "$ROOT/usr/bin/mksquashfs")
as_root "${mksquashfs[@]}" "$ROOT" "$ISO/arch/aarch64/airootfs.sfs" -noappend -comp zstd -Xcompression-level 15 -b 1M \
  -e boot/initramfs-live.img -quiet
(cd "$ISO/arch/aarch64" && sha512sum airootfs.sfs >airootfs.sha512)
# Each laptop's ADSP firmware, which the boot image copies before it looks for the stick (USB-C on X1 laptops).
"$here/tools/model-firmware.sh" early "$ROOT" /etc/bootaarch-live-dtbs.list "$ISO/arch/aarch64/qcom-firmware"
cp "$BUILD/BOOTAA64.EFI" "$ISO/EFI/BOOT/BOOTAA64.EFI"
# The compliance record also goes at the ISO's root, so tools/compliance-check.sh can read it straight out of the
# finished image and tie the record to the artifact (a detached build/compliance directory alone cannot pass).
cp -a "$BUILD/compliance" "$ISO/bootaarch-compliance"
# The EFI partition: just big enough for the boot image, plus room for FAT's own tables.
efi_kib=$(( $(stat -c %s "$BUILD/BOOTAA64.EFI") / 1024 + 8192 ))
mkfs.fat -F 32 -n BOOTAA_EFI -C "$BUILD/efiboot.img" "$efi_kib" >/dev/null
mmd -i "$BUILD/efiboot.img" ::/EFI ::/EFI/BOOT
mcopy -i "$BUILD/efiboot.img" "$BUILD/BOOTAA64.EFI" ::/EFI/BOOT/BOOTAA64.EFI
rm -f "$IMAGE"
# Arch's archiso layout for a UEFI-only ISO: the EFI partition appended after the ISO file system, listed in a GPT for
# a USB stick and as the El Torito EFI boot image for a CD drive.
xorriso -as mkisofs -iso-level 3 -full-iso9660-filenames -joliet -joliet-long -rational-rock \
  -volid "$LABEL" -appid "bootaarch live system" -publisher "bootaarch" \
  -partition_offset 16 -append_partition 2 C12A7328-F81F-11D2-BA4B-00A0C93EC93B "$BUILD/efiboot.img" \
  -appended_part_as_gpt -e --interval:appended_partition_2:all:: -no-emul-boot \
  -output "$IMAGE" "$ISO" 2>&1 | grep -vE '^xorriso : (UPDATE|NOTE)' | sed 's/^/  /' || true
[[ -s $IMAGE ]] || die "xorriso made no ISO"
rm -rf "$ISO" "$BUILD/efiboot.img"
(cd "$BUILD" && sha256sum "$(basename "$IMAGE")" >"$(basename "$IMAGE").sha256")
say "  $(du -h --apparent-size "$IMAGE" | cut -f1), label $LABEL, sha256 in $(basename "$IMAGE").sha256"

step "Compliance gate"
# The material assembled above is inside the ISO; now gate the finished image. A dated copy stays beside the ISO
# for upload with the release.
gate_args=(check "$BUILD/compliance" "$IMAGE")
[[ $RELEASE == yes ]] && gate_args+=(--release)
if ! "$here/tools/compliance-check.sh" "${gate_args[@]}"; then
  if [[ $RELEASE == yes ]]; then die "compliance check failed; release blocked"; fi
  die "compliance check failed; this image must not be published"
fi
rm -rf "$BUILD/compliance-$(date +%Y%m%d)"
cp -a "$BUILD/compliance" "$BUILD/compliance-$(date +%Y%m%d)"
