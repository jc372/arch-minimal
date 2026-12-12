#!/bin/bash
# Makes the VM test's disks, as plain files, without root:
#   build/test/windows.img  64 GiB, laid out like a Windows laptop with 41 GiB unallocated between Windows and its
#                           recovery partition. The installer must install there and leave the rest unchanged.
#   build/test/full.img     16 GiB, every sector in a partition. The installer must refuse it.
# Each partition's contents are recorded in build/test/<disk>.sha256, so verify-disk.sh can prove nothing changed.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
out=$here/build/test
mkdir -p "$out"

fill() {   # fill IMAGE START_MIB MIB: random data, so any change shows in the checksum
  dd if=/dev/urandom of="$1" bs=1M seek="$2" count="$3" conv=notrunc status=none
}

rm -f "$out/windows.img" "$out/full.img"
truncate -s 64G "$out/windows.img"
sfdisk -q "$out/windows.img" <<'EOF'
label: gpt
start=1MiB, size=260MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system partition"
size=16MiB, type=E3C9E316-0B5C-4DB8-817D-F92DF00215AE, name="Microsoft reserved partition"
size=20GiB, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Basic data partition"
start=63GiB, size=1000MiB, type=DE94BBA4-06D1-4D40-A16A-BFD50179D6AC, name="Windows recovery"
EOF
# A Windows EFI partition with a boot manager in it, the Windows partition's first and last 32 MiB, and recovery.
mkfs.fat -F 32 -n SYSTEM -C "$out/esp.img" $(( 260 * 1024 )) >/dev/null
mmd -i "$out/esp.img" ::/EFI ::/EFI/Microsoft ::/EFI/Microsoft/Boot ::/EFI/Boot
head -c 2M /dev/urandom >"$out/bootmgfw.efi"
mcopy -i "$out/esp.img" "$out/bootmgfw.efi" ::/EFI/Microsoft/Boot/bootmgfw.efi
mcopy -i "$out/esp.img" "$out/bootmgfw.efi" ::/EFI/Boot/bootaa64.efi
dd if="$out/esp.img" of="$out/windows.img" bs=1M seek=1 conv=notrunc status=none
rm -f "$out/esp.img" "$out/bootmgfw.efi"
fill "$out/windows.img" 277 32
fill "$out/windows.img" $(( 277 + 20 * 1024 - 32 )) 32
fill "$out/windows.img" $(( 63 * 1024 )) 1000

truncate -s 16G "$out/full.img"
sfdisk -q "$out/full.img" <<'EOF'
label: gpt
start=1MiB, size=260MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system partition"
type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="Basic data partition"
EOF
fill "$out/full.img" 1 260
fill "$out/full.img" 300 64

for disk in windows full; do
  "$here/test/verify-disk.sh" record "$out/$disk.img"
done
