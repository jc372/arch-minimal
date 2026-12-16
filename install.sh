#!/bin/bash
# bootaarch: install Arch Linux ARM with a lean KDE Plasma desktop on a Snapdragon laptop, one step at a time.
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
# /var/log/bootaarch-install.log on the new system. Passwords are typed into the programs that need them
# (cryptsetup, passwd); from the graphical installer they pass through this script in memory, to those programs'
# input, and never into a command line, a file or the log.
#
#   bash install.sh             install, asking before each step
#   DRY_RUN=1 bash install.sh   ask every question and print every command, but change nothing
#   bash install.sh --list-disks  each disk and what this installer can do with it, one per line, then stop
#
# The graphical installer (gui/) runs this same script. It gives every answer in an ANSWER_<NAME> variable (an
# answer given that way isn't asked), and the two secrets, the disk passphrase and the user's password, one per
# line through the file descriptor named in SECRETS_FD: never in the environment, a file or the log.
#
# Read it top to bottom: the steps run in the order they are written.
set -Eeuo pipefail   # -E: the clean-up after a failure (rollback) also runs for failures inside functions

here=$(cd "$(dirname "$0")" && pwd)
DRY_RUN=${DRY_RUN:-0}
TARGET=/mnt/bootaarch
LOG=/tmp/bootaarch-install.log
WORK=/tmp/bootaarch          # pacman databases for the plan, outside the live system's own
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
  plymouth                                              # draws the disk passphrase prompt on the screen
  zram-generator                                        # compressed swap in memory
)

# The desktop: a lean KDE Plasma, the set the Zenbook A16 runs. No apps beyond a terminal, a file manager and a
# browser; those come later, from the desktop. (chromium comes from Arch Linux ARM, listed first; files/snapdragon's
# chromium-flags.conf turns on Snapdragon's video decoder.)
DESKTOP=(
  plasma-desktop sddm sddm-kcm plasma-nm plasma-pa powerdevil bluedevil kscreen   # desktop, login, settings
  kde-gtk-config breeze-gtk xdg-desktop-portal-kde xdg-user-dirs                  # GTK apps and portals
  pipewire pipewire-alsa pipewire-pulse pipewire-jack pipewire-libcamera wireplumber  # sound and cameras
  bluez bluez-utils power-profiles-daemon                                         # Bluetooth, power modes
  noto-fonts noto-fonts-cjk-vf noto-fonts-emoji                                   # fonts for every script
  konsole dolphin chromium                                                        # terminal, files, browser
  qt6-declarative python polkit                                                   # what Jigs needs
)

# ── helpers ────────────────────────────────────────────────────────────────────────────────────────────────────

say()  { printf '%s\n' "$*"; }
step() { printf '\n\033[1m━━ %s\033[0m\n' "$*"; }
die()  {
  printf '\ninstall.sh: %s\n' "$*" >&2
  # After step 7 adds the partitions: remove them again (rollback, below).
  [[ ${ROLLBACK_ARMED:-no} == yes ]] && rollback 1
  exit 1
}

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
# The graphical installer shows each step as it runs, so there it doesn't wait.
GUI=${ARCHMIN_GUI:-0}
pause() { [[ $GUI == 1 ]] || read -rp "  Press Enter to continue, or Ctrl+C to stop. " _; }

# ask VAR "question" default. An answer already given in ANSWER_VAR is shown instead of asked.
ask() {
  local answer given="ANSWER_$1"
  if [[ -n ${!given:-} ]]; then
    printf -v "$1" '%s' "${!given}"
    say "  $2: ${!given}"
    return
  fi
  read -rp "  $2${3:+ [$3]}: " answer
  printf -v "$1" '%s' "${answer:-$3}"
}

# The secrets from the graphical installer, when it runs this. The text installer leaves them empty: cryptsetup and
# passwd ask for them themselves.
PASSPHRASE='' USER_PASSWORD=''
if [[ -n ${SECRETS_FD:-} ]]; then
  IFS= read -r PASSPHRASE <&"$SECRETS_FD" || true
  IFS= read -r USER_PASSWORD <&"$SECRETS_FD" || true
  exec {SECRETS_FD}<&-
fi

# pacman reading the plan's own databases, not the live system's.
plan_pacman() { pacman --config "$WORK/pacman.conf" --dbpath "$WORK/db" "$@"; }

# ── Disks ─────────────────────────────────────────────────────────────────────────────────────────────────────

# The disk this runs from: the stick, or the ISO's CD drive (which lsblk leaves out anyway, below).
BOOTED_FROM=$(findmnt -no SOURCE /run/archiso/bootmnt 2>/dev/null || findmnt -no SOURCE / 2>/dev/null || true)
BOOTED_FROM=$(lsblk -no PKNAME "$BOOTED_FROM" 2>/dev/null | head -1 || true)

# The largest unallocated region of a GPT disk, as "start_sector sectors", from sfdisk's read-only free list.
largest_free() {
  sfdisk --list-free --quiet "$1" 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && $3 > best {best = $3; start = $1} END {if (best) print start, best}'
}

# A disk with nothing on it at all: no partition table and no file system or other signature anywhere wipefs looks.
# A virtual machine's new disk, or a new second drive. A laptop's own disk is never blank: on Snapdragon it also holds
# the firmware's partitions, which only the maker's recovery image puts back. If wipefs or lsblk can't read the disk,
# it isn't blank.
is_blank() {
  local signatures partitions
  signatures=$(wipefs --noheadings "/dev/$1" 2>/dev/null) || return 1
  partitions=$(lsblk -nro PARTN "/dev/$1" 2>/dev/null) || return 1
  [[ -z $signatures && -z $(tr -d ' \n' <<<"$partitions") ]]
}

# The partition entries of an sfdisk dump. An empty table (a blank disk's) has none, and that isn't a failure: a
# failing grep inside <( ) would set off the rollback in that subshell.
partition_lines() { grep -E '^[^ ]+ +: start=' || true; }

# A disk's partitions, one per line, tab-separated: node  start  sectors  type  name  uuid
partitions_of() {
  { sfdisk --dump "/dev/$1" 2>/dev/null || true; } | partition_lines | awk '{
    node = $1
    match($0, /start= *[0-9]+/); start = substr($0, RSTART, RLENGTH); gsub(/[^0-9]/, "", start)
    match($0, /size= *[0-9]+/);  size = substr($0, RSTART, RLENGTH);  gsub(/[^0-9]/, "", size)
    type = ""; if (match($0, /type=[^,]+/)) type = substr($0, RSTART + 5, RLENGTH - 5)
    name = ""; if (match($0, /name="[^"]*"/)) name = substr($0, RSTART + 6, RLENGTH - 7)
    uuid = ""; if (match($0, /uuid=[^,]+/)) uuid = substr($0, RSTART + 5, RLENGTH - 5)
    printf "%s\t%s\t%s\t%s\t%s\t%s\n", node, start, size, type, name, uuid }'
}

# Partition types a disk may hold and still be offered for erasing: Linux's own, EFI system partitions, and Windows'
# (basic data, reserved, recovery). A Snapdragon laptop's firmware partitions (NHLOS, UpdateCapsule, ToolsFv...)
# have types of their own, as does any other maker's partition this doesn't know: a disk with any of them is never
# erased, since only the maker's recovery image puts them back, and the laptop may not work without them.
# GPT type GUIDs, and MBR type codes for disks with the older table.
LINUX_TYPES='0FC63DAF-8483-4772-8E79-3D69D8477DE4 B921B045-1DF0-41C3-AF44-4C6F280D3FAE
4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709 933AC7E1-2EB4-4F13-B844-0E14E2AEF915 83'
WINDOWS_TYPES='EBD0A0A2-B9E5-4433-87C0-68B6B72699C7 E3C9E316-0B5C-4DB8-817D-F92DF00215AE
DE94BBA4-06D1-4D40-A16A-BFD50179D6AC 07 27 0c 0b'
ERASABLE_TYPES="C12A7328-F81F-11D2-BA4B-00A0C93EC93B $LINUX_TYPES $WINDOWS_TYPES
0657FD6D-A4AB-43C4-84E5-0933C84B4F4F E6D6D379-F507-44C2-A23C-238F2A3DF928 A19D880F-05FC-4D3B-A006-743F0F84911E
82 8e fd ef"
# Prints why a disk can't be erased, or nothing if it can be.
not_erasable() {
  local node type name others=()
  while IFS=$'\t' read -r node _ _ type name _; do
    [[ -n $node ]] || continue
    grep -qiwF -- "$type" <<<"$ERASABLE_TYPES" || others+=("${name:-${node##*/}}")
  done < <(partitions_of "$1")
  (( ${#others[@]} == 0 )) || printf 'it holds partitions that are not Linux'"'"'s, EFI'"'"'s or Windows'"'"' (on a Snapdragon laptop, the firmware'"'"'s; only its maker'"'"'s recovery puts them back): %s' "$(printf '%s, ' "${others[@]}" | sed 's/, $//')"
}
# The Windows partitions on a disk (basic data, reserved, recovery), by name: erasing deletes them too.
windows_partitions() {
  local node type name found=()
  while IFS=$'\t' read -r node _ _ type name _; do
    [[ -n $node ]] && grep -qiwF -- "$type" <<<"$WINDOWS_TYPES" && found+=("${node##*/} (${name:-Windows})")
  done < <(partitions_of "$1")
  (( ${#found[@]} )) && printf '%s, ' "${found[@]}" | sed 's/, $//'
  return 0
}

# The system on an ext2/3/4 partition, from its os-release, read without mounting it (debugfs); nothing for others.
# Prints "ID<TAB>PRETTY_NAME".
os_of() {
  local node=$1 file text
  [[ $(lsblk -no FSTYPE "$node" 2>/dev/null | head -1) == ext[234] ]] || return 0
  for file in /usr/lib/os-release /etc/os-release /@/usr/lib/os-release; do
    text=$(debugfs -R "cat $file" "$node" 2>/dev/null) || continue
    grep -q '^ID=' <<<"$text" || continue
    printf '%s\t%s\n' "$(sed -n 's/^ID="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' <<<"$text" | head -1)" \
      "$(sed -n 's/^PRETTY_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' <<<"$text" | head -1)"
    return 0
  done
}

# Linux swap and LVM: Linux's too, for picking (below), not for anything else.
PICKABLE_TYPES="$LINUX_TYPES 0657FD6D-A4AB-43C4-84E5-0933C84B4F4F E6D6D379-F507-44C2-A23C-238F2A3DF928 82 8e"
ESP_TYPE=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
# What an EFI partition holds, looked at through a read-only mount (which writes nothing), on one line, tab-separated:
#   windows (yes if \EFI\Microsoft is there: Windows starts from it)  folders in \EFI  newest file's date
#   UUIDs its boot files name for a root (cryptdevice=UUID=, rd.luks.name=, root=UUID=, root=PARTUUID=), space-separated
# Fails if it can't be read.
esp_look() {
  local node=$1 dir windows=no folders newest uuids status=0
  dir=$(mktemp -d /tmp/bootaarch-esp.XXXXXX) || return 1
  if mount -t vfat -o ro,nodev,nosuid,noexec "$node" "$dir" 2>/dev/null; then
    [[ -d $dir/EFI/Microsoft || -d $dir/efi/microsoft || -d $dir/EFI/MICROSOFT ]] && windows=yes
    folders=$(find "$dir" -mindepth 2 -maxdepth 2 -ipath "$dir/efi/*" -type d -printf '%f\n' 2>/dev/null | sort | paste -sd, || true)
    newest=$(find "$dir" -type f -printf '%TY-%Tm-%Td\n' 2>/dev/null | sort | tail -1 || true)
    # The kernel command line, in limine.conf or inside the boot images (UKIs): the root it starts.
    uuids=$(grep -rhaoE '(cryptdevice=UUID=|rd\.luks\.(name|uuid)=(luks-)?|root=(UUID|PARTUUID)=)[0-9a-fA-F-]{36}' "$dir" 2>/dev/null |
      grep -oE '[0-9a-fA-F-]{36}$' | tr 'A-F' 'a-f' | sort -u | paste -sd' ' || true)
    umount "$dir" 2>/dev/null || status=1
  else
    status=1
  fi
  rmdir "$dir" 2>/dev/null || true
  (( status == 0 )) || return 1
  printf '%s\t%s\t%s\t%s\n' "$windows" "${folders:--}" "${newest:--}" "${uuids:--}"
}

# Every partition of a GPT disk, in the order they lie on it, and whether an install may take its place ("pick").
# Pickable, by partition type only (never by the file system on it: the firmware's ToolsFv holds ext4): a Linux
# partition (Linux file system, root, home, swap, LVM; encrypted ones too), such as a previous install's BOOTAARCH_ROOT (ARCH_ROOT before 2026-12-16) or
# another distribution's; or an EFI partition Windows doesn't start from, such as a previous install's BOOTAARCH_EFI (ARCH_EFI before).
# Never: Windows' partitions, the laptop's firmware partitions, any other type, anything in use, or an EFI partition
# that can't be read. One per line, tab-separated:
#   node  lo  hi  size  fstype  partlabel  label  kind  status  os_name  partner  booted  detail
# lo and hi: the sectors an install there can use if this partition is the first (lo) or last (hi) of those picked:
#   from the end of the partition before it to the start of the one after it, unallocated space included.
# size: as lsblk gives it (450M, 48G). kind: linux, efi, windows, other. status: ok, or why it can't be picked.
# partner: the other half of an install: for an EFI partition, the root partition its boot files start; for a root
#   partition, the EFI partition that starts it (- if none). The two can only be picked together.
# booted: the firmware boot entries that start from it, or from its partner EFI partition (- if none): a working
#   install. detail: what identifies it, in words.
partition_list() {
  local disk=$1 sector first last i j n u fs label kind status os lo hi look entries detail
  local -a node start size type name partuuid fsuuid partner booted esp_folders esp_newest esp_uuids esp_windows esp_ok
  first=$( { sfdisk --dump "/dev/$disk" 2>/dev/null || true; } | sed -n 's/^first-lba: *//p')
  last=$( { sfdisk --dump "/dev/$disk" 2>/dev/null || true; } | sed -n 's/^last-lba: *//p')
  [[ -n $first && -n $last ]] || return 0
  sector=$(cat "/sys/block/$disk/queue/logical_block_size")
  entries=$(efibootmgr 2>/dev/null || true)
  while IFS=$'\t' read -r n s z t m u; do
    [[ -n $n ]] || continue
    [[ $m == - ]] && m=''
    node+=("$n") start+=("$s") size+=("$z") type+=("${t^^}") name+=("$m") partuuid+=("${u,,}")
    fsuuid+=("$(lsblk -dno UUID "$n" 2>/dev/null | tr 'A-F' 'a-f')")
    partner+=(-) booted+=(-) esp_folders+=(-) esp_newest+=(-) esp_uuids+=(-) esp_windows+=(no) esp_ok+=(yes)
  done < <(partitions_of "$disk" | sort -t$'\t' -k2,2n | awk -F'\t' -v OFS='\t' '{for (k = 1; k <= NF; k++) if ($k == "") $k = "-"; print}')
  # First, what each EFI partition holds and starts, and the firmware entries that start from it.
  for (( i = 0; i < ${#node[@]}; i++ )); do
    [[ ${type[i]} == "$ESP_TYPE" ]] || continue
    if look=$(esp_look "${node[i]}"); then
      IFS=$'\t' read -r 'esp_windows[i]' 'esp_folders[i]' 'esp_newest[i]' 'esp_uuids[i]' <<<"$look"
    else
      esp_ok[i]=no
    fi
    booted[i]=$(grep -iF "${partuuid[i]}" <<<"$entries" | sed -n 's/^Boot[0-9A-Fa-f]\{4\}\*\{0,1\} *\([^\t]*\)\t.*/\1/p' |
      sed 's/ *$//' | paste -sd, || true)
    [[ -n ${booted[i]} ]] || booted[i]=-
    if [[ ${esp_uuids[i]} != - ]]; then
      for u in ${esp_uuids[i]}; do
        for (( j = 0; j < ${#node[@]}; j++ )); do
          [[ $j != "$i" && ( ${fsuuid[j]} == "$u" || ${partuuid[j]} == "$u" ) ]] || continue
          partner[i]=${node[j]##*/} partner[j]=${node[i]##*/} booted[j]=${booted[i]}
        done
      done
    fi
  done
  for (( i = 0; i < ${#node[@]}; i++ )); do
    fs=$(lsblk -dno FSTYPE "${node[i]}" 2>/dev/null | head -1)
    label=$(lsblk -dno LABEL "${node[i]}" 2>/dev/null | head -1)
    n=$(lsblk -dno SIZE "${node[i]}" 2>/dev/null | tr -d ' ')
    [[ -n $n ]] || n=$(( size[i] * sector / 1024**3 ))G
    lo=$(( i == 0 ? first : start[i-1] + size[i-1] ))
    hi=$(( i == ${#node[@]} - 1 ? last + 1 : start[i+1] ))
    status=ok os=- detail=''
    if grep -qiwF -- "${type[i]}" <<<"$WINDOWS_TYPES"; then
      kind=windows status="Windows'"
    elif [[ ${type[i]} == "$ESP_TYPE" ]]; then
      kind=efi
    elif grep -qiwF -- "${type[i]}" <<<"$PICKABLE_TYPES"; then
      kind=linux
    else
      kind=other status="not Linux's or EFI's (on a Snapdragon laptop, the firmware's)"
    fi
    # In use: mounted, unlocked or swap, itself or anything on it.
    if [[ $status == ok ]] && lsblk -nro MOUNTPOINTS,TYPE "${node[i]}" 2>/dev/null | grep -qE '^/|\[SWAP\]|crypt|lvm'; then
      status="in use"
    fi
    if [[ $kind == efi ]]; then
      [[ ${esp_ok[i]} == yes ]] || { [[ $status == ok ]] && status="can't be read, so what it holds isn't known"; }
      [[ ${esp_windows[i]} == yes && $status == ok ]] && status="Windows starts from it"
      if [[ ${esp_ok[i]} == yes ]]; then
        [[ ${esp_folders[i]} != - ]] && detail+="holds EFI/${esp_folders[i]//,/, EFI/} · " || detail+="empty: no boot loader in it · "
      fi
      [[ ${esp_newest[i]} != - ]] && detail+="newest file ${esp_newest[i]} · "
      [[ ${partner[i]} != - ]] && detail+="starts the system on ${partner[i]} · "
    elif [[ $kind == linux ]]; then
      os=$(os_of "${node[i]}" | cut -f2)
      [[ -n $os ]] || os=-
      [[ $fs == crypto_LUKS ]] && detail+="encrypted, ID ${fsuuid[i]:0:8} · "
      if [[ ${partner[i]} != - ]]; then
        detail+="started by the EFI partition ${partner[i]} · "
      else
        detail+="no EFI partition on this disk starts it · "
      fi
    fi
    [[ ${booted[i]} != - ]] && detail+="the firmware's boot entry \"${booted[i]}\" starts it: A WORKING INSTALL · "
    detail=${detail% · }
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${node[i]}" "$lo" "$hi" "$n" "${fs:--}" \
      "${name[i]:--}" "${label:--}" "$kind" "$status" "$os" "${partner[i]}" "${booted[i]}" "${detail:--}" | tr -d '|;'
  done
}

# The space the picked partitions free: they must all be pickable, lie side by side (no other partition between
# them), and take both halves of an install (an EFI partition and the root it starts) or neither. Prints
# "start_sector sectors" (the unallocated space next to them included), or why not, on stderr, and fails.
pick_region() {
  local disk=$1 sector list wanted='' p line count=0 firsti=-1 lasti=-1 i=0 lo hi partner
  shift
  sector=$(cat "/sys/block/$disk/queue/logical_block_size")
  list=${PICK_LIST_GIVEN:-$(partition_list "$disk")}
  (( $# )) || { echo "no partition picked" >&2; return 1; }
  for p in "$@"; do
    [[ $p == /dev/* ]] || p=/dev/$p
    line=$(awk -F'\t' -v n="$p" '$1 == n' <<<"$list")
    [[ -n $line ]] || { echo "$p isn't a partition of $disk" >&2; return 1; }
    [[ $(cut -f9 <<<"$line") == ok ]] || { echo "$p can't be picked: $(cut -f9 <<<"$line")" >&2; return 1; }
    [[ $wanted != *" $p "* ]] || { echo "$p is picked twice" >&2; return 1; }
    wanted+=" $p "
  done
  for p in $wanted; do
    partner=$(awk -F'\t' -v n="$p" '$1 == n {print $11}' <<<"$list")
    [[ $partner == - || $wanted == *" /dev/$partner "* ]] ||
      { echo "$p and /dev/$partner are one install (an EFI partition and the system it starts): pick both or neither" >&2; return 1; }
  done
  while IFS=$'\t' read -r p l h _; do
    if [[ $wanted == *" $p "* ]]; then
      (( firsti < 0 )) && firsti=$i lo=$l
      lasti=$i hi=$h count=$(( count + 1 ))
    fi
    i=$(( i + 1 ))
  done <<<"$list"
  (( lasti - firsti + 1 == count )) || { echo "the picked partitions aren't side by side: another partition lies between them" >&2; return 1; }
  (( (hi - lo) * sector / 1024**3 >= MIN_GIB )) || { echo "the picked partitions give $(( (hi - lo) * sector / 1024**3 )) GiB; $MIN_GIB GiB are needed" >&2; return 1; }
  printf '%s %s\n' "$lo" $(( hi - lo ))
}

# Every disk and what this installer can do with it. DISKS: one line each, tab-separated:
#   name  size  model (- if none)  verdict  GiB  note  ways  erase-GiB  erase-note  windows  partitions
# windows: the Windows partitions erasing would delete (- if none).
# partitions: every partition of a GPT disk, in the order they lie on it, ";"-separated, each
#   "node|lo|hi|size|fstype|partlabel|label|kind|status|os name|partner|booted|detail", as partition_list says
#   (- if none).
# verdict: free (GPT, enough unallocated space), blank, small (not enough space), table (not GPT), mounted.
# ways: what can be done with it, comma-separated, safest first:
#   free     into its unallocated space (nothing existing changes)
#   blank    a new partition table on a disk with nothing on it
#   pick     delete partitions you pick, side by side (a previous install's BOOTAARCH_EFI and BOOTAARCH_ROOT, another
#            distribution's...), and install in the space they used: given as pick:<partition>+<partition>...
#   erase    erase the whole disk: only a disk holding nothing but Linux, EFI and Windows partitions
# CANDIDATES: the disks with some way; BLANK: the blank ones.
scan_disks() {
  local name size model label free sector free_gib verdict note ways erase_gib erase_note disk_gib
  local windows parts node lo hi gib fs plabel plab kind status os_name partner booted detail
  DISKS=() CANDIDATES=() BLANK=()
  while read -r name size model; do
    [[ $name == "$BOOTED_FROM" ]] && continue
    # A disk with no partition table makes sfdisk fail: its label is then empty.
    label=$( { sfdisk --dump "/dev/$name" 2>/dev/null || true; } | sed -n 's/^label: *//p')
    free=$(largest_free "/dev/$name" || true)
    sector=$(cat "/sys/block/$name/queue/logical_block_size")
    free_gib=0
    [[ -n $free ]] && free_gib=$(( ${free#* } * sector / 1024**3 ))
    if [[ -z $label ]] && is_blank "$name"; then
      free_gib=$(( $(cat "/sys/block/$name/size") * 512 / 1024**3 ))
      verdict=blank note="blank: nothing on it, $free_gib GiB (a GPT partition table is added first, after you confirm)"
    elif [[ $label != gpt ]]; then
      verdict=table note="partition table: ${label:-none} (only GPT disks are used)"
    else
      verdict=free note="largest unallocated space: $free_gib GiB"
    fi
    (( free_gib >= MIN_GIB )) || { [[ $verdict == table ]] || verdict=small; }
    if [[ $verdict == free || $verdict == blank ]] && lsblk -no MOUNTPOINTS "/dev/$name" | grep -q .; then
      verdict=mounted note="$note; something on it is mounted"
    fi
    [[ $verdict == small ]] && note="$note (needs $MIN_GIB GiB)"
    ways=() erase_gib=0 erase_note=- windows=- parts=()
    [[ $verdict == free || $verdict == blank ]] && ways+=("$verdict")
    if [[ $label == gpt ]]; then
      while IFS=$'\t' read -r node lo hi gib fs plabel plab kind status os_name partner booted detail; do
        [[ -n $node ]] && parts+=("${node##*/}|$lo|$hi|$gib|$fs|$plabel|$plab|$kind|$status|$os_name|$partner|$booted|$detail")
      done < <(partition_list "$name")
    fi
    if [[ $verdict != mounted && $verdict != blank ]] && ! lsblk -no MOUNTPOINTS "/dev/$name" | grep -q .; then
      printf '%s\n' "${parts[@]}" | awk -F'|' '$9 == "ok"' | grep -q . && ways+=(pick)
      disk_gib=$(( $(cat "/sys/block/$name/size") * 512 / 1024**3 ))
      erase_note=$(not_erasable "$name")
      if [[ -z $erase_note ]] && (( disk_gib >= MIN_GIB )); then
        ways+=(erase) erase_gib=$disk_gib erase_note=-
        windows=$(windows_partitions "$name"); [[ -n $windows ]] || windows=-
      fi
      [[ -n $erase_note ]] || erase_note=-
    fi
    DISKS+=("$name"$'\t'"$size"$'\t'"${model:--}"$'\t'"$verdict"$'\t'"$free_gib"$'\t'"$note"$'\t'"$(IFS=,; echo "${ways[*]:--}")"$'\t'"$erase_gib"$'\t'"$erase_note"$'\t'"$windows"$'\t'"$(IFS=';'; echo "${parts[*]:--}")")
    (( ${#ways[@]} )) && CANDIDATES+=("$name")
    [[ $verdict == blank ]] && BLANK+=("$name")
  done < <(lsblk -dno NAME,SIZE,MODEL -e 7,11,251,252 2>/dev/null)
  return 0
}

if [[ ${1:-} == --list-disks ]]; then
  [[ $EUID -eq 0 ]] || die "run as root"
  scan_disks
  (( ${#DISKS[@]} == 0 )) || printf '%s\n' "${DISKS[@]}"
  exit 0
fi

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
online() { curl -fsSIL -o /dev/null --max-time 10 http://mirror.archlinuxarm.org/aarch64/core/core.db 2>/dev/null; }
# The live system's clock starts a month or more behind, which makes the server's certificate look not yet valid:
# set it first (files/live/bootaarch-set-clock).
if [[ -x /usr/lib/bootaarch/bootaarch-set-clock && $DRY_RUN != 1 ]]; then
  /usr/lib/bootaarch/bootaarch-set-clock 2>&1 | sed "s/^/  /" || true
fi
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

# Arch Linux ARM comes from its own mirrors: only what it doesn't package comes from Omarchy's servers. Omarchy also
# keeps a copy of Arch Linux ARM taken when each of its channels was tested: a choice for when a newer package doesn't
# work with its kernel, never the default.
case $CHANNEL in
  stable) SNAPSHOT=https://arm-stable-mirror.omarchy.org ;;
  rc)     SNAPSHOT=https://arm-rc-mirror.omarchy.org ;;
esac
OFFICIAL=http://mirror.archlinuxarm.org   # plain HTTP; pacman checks every package's signature
dated() { curl -fsIL --max-time 10 "$1/aarch64/core/core.db" | sed -n 's/^[Ll]ast-[Mm]odified: *//p' | tail -1 | tr -d '\r'; }
say ""
say "  Arch Linux ARM (core, extra, alarm), from:"
say "    official  Arch Linux ARM's own mirrors, updated $(dated "$OFFICIAL" || echo '?') (default)"
say "    snapshot  Omarchy's copy tested with the $CHANNEL kernel, updated $(dated "$SNAPSHOT" || echo '?')"
ask ARM_SOURCE "Arch Linux ARM from" official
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
# Downloads go to the new system's cache, the first CacheDir; the stick's packages are still found in the second.
# Started from an ISO, the live system's own folders are in memory, too small for a desktop's packages.
sed -i "s|^\[options\]|[options]\nCacheDir = $TARGET/var/cache/pacman/pkg/\nCacheDir = /var/cache/pacman/pkg/|" "$WORK/pacman.conf"
# The keys every package's signature is checked against: a keyring of the installer's own, made here from the keyring
# packages on the stick (Arch Linux ARM's and Omarchy's), not the live system's /etc/pacman.d/gnupg. An A16 install
# stopped on that one (2026-12-13): "key 68B3537F... is unknown" (Arch Linux ARM's build key), "keyring is not
# writable", for every package, on every try. pacstrap checks with the host's keyring, whatever its -K does.
say "  A keyring for checking the packages' signatures, from the Arch Linux ARM and Omarchy keyring packages:"
rm -rf "$WORK/gnupg"
# Made in a dry run too: it changes nothing outside /tmp, and the package lists below are read with it.
printf '  \033[36m$ pacman-key --gpgdir %s --init; pacman-key --gpgdir %s --populate archlinuxarm omarchy\033[0m\n' "$WORK/gnupg" "$WORK/gnupg"
pacman-key --gpgdir "$WORK/gnupg" --init >/dev/null 2>&1 || die "pacman-key --init failed"
pacman-key --gpgdir "$WORK/gnupg" --populate archlinuxarm omarchy >/dev/null 2>&1 || die "pacman-key --populate failed"
pacman-key --gpgdir "$WORK/gnupg" --list-keys 68B3537F39A313B3E574D06777193F152BDBE6A6 >/dev/null 2>&1 ||
  die "the new keyring lacks Arch Linux ARM's build key (68B3537F...): is archlinuxarm-keyring on the stick?"
sed -i "s|^\[options\]|[options]\nGPGDir = $WORK/gnupg/|" "$WORK/pacman.conf"
say ""
say "  The new system's /etc/pacman.conf repos, in the order pacman searches them:"
grep -E '^\[|^Server|^Include' "$WORK/pacman.conf" | grep -v '^\[options\]' | sed 's/^/    /'
say "    mirror: $MIRROR"
# Read-only, so it runs in a dry run too: it downloads the package lists into $WORK, for the plan.
printf '  \033[36m$ pacman --config %s --dbpath %s -Sy\033[0m\n' "$WORK/pacman.conf" "$WORK/db"
plan_pacman -Sy

# ── 4. Your laptop ─────────────────────────────────────────────────────────────────────────────────────────────

step "4. Your laptop"
# ARM firmware tables need not expose DMI (VirtualBox included). Missing identity
# is not an install failure: model-specific settings are optional.
FIRMWARE_NAME="$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null || true) $(cat /sys/class/dmi/id/product_name 2>/dev/null || true)"
[[ $FIRMWARE_NAME == ' ' ]] && FIRMWARE_NAME=''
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
# from Windows during package selection. A Vivobook S15 firmware workaround runs after package installation.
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
  grep -zFqx 'asus,vivobook-s15-x1p4' /sys/firmware/devicetree/base/compatible && SNAPDRAGON_PACKAGES+=(dtc)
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

step "5. Where to install"
say "  Normally this installer never changes, moves, resizes or formats a partition that already exists: it adds two"
say "  new partitions in space no partition uses, and checks afterwards that every existing partition is unchanged."
say "  Make room first if you need to, for example by shrinking Windows' partition in Windows' Disk Management."
say "  Only if you choose it, and type DELETE to confirm, it can instead:"
say "    pick     delete partitions you pick, side by side, and install in the space they used (with the"
say "             unallocated space next to them): a previous install's BOOTAARCH_EFI and BOOTAARCH_ROOT, another"
say "             distribution's (Ubuntu's)... Only Linux partitions, and EFI partitions Windows doesn't start from."
say "    erase    erase a whole disk, Windows included, but never one holding a Snapdragon laptop's firmware"
say "             partitions (or any partition that isn't Linux's, EFI's or Windows')"
say ""
say "  Disks (the stick this runs from is left out):"
scan_disks
for line in "${DISKS[@]}"; do
  IFS=$'\t' read -r name size model _ _ note ways erase_gib erase_note windows parts <<<"$line"
  [[ $model == - ]] && model=''
  say "    $name  $size  $model  —  $note"
  if [[ $parts != - ]]; then
    IFS=';' read -ra entries <<<"$parts"
    for entry in "${entries[@]}"; do
      IFS='|' read -r node _ _ gib fs plabel plab _ status os_name _ _ detail <<<"$entry"
      what=''
      [[ $plabel != - ]] && what="\"$plabel\""
      [[ $plab != - && $plab != "$plabel" ]] && what+=" ($plab)"
      printf -v row '%-14s %6s  %-12s %-30s' "$node" "$gib" "$([[ $fs != - ]] && echo "$fs")" "$what"
      say "        $([[ $status == ok ]] && echo "pick " || echo "     ") $row$([[ $os_name != - ]] && echo " $os_name")$([[ $status != ok ]] && echo "  [$status]")"
      [[ $detail == - ]] || say "                             $detail"
    done
  fi
  [[ ,$ways, == *,erase,* ]] && say "        erase: possible, $erase_gib GiB$([[ $windows != - ]] && echo ", deleting Windows too: $windows")"
  [[ $erase_note != - ]] && say "        never erased: $erase_note"
done
if (( ${#CANDIDATES[@]} == 0 )); then
  die "no disk has $MIN_GIB GiB of unallocated space, partitions to install over, or can be erased. Nothing was changed."
fi
ask DISK_NAME "Disk to install on" "${CANDIDATES[0]}"
[[ " ${CANDIDATES[*]} " == *" $DISK_NAME "* ]] || die "$DISK_NAME is not one of: ${CANDIDATES[*]}. Nothing was changed."
DISK=/dev/$DISK_NAME
SECTOR=$(cat "/sys/block/$DISK_NAME/queue/logical_block_size")
if lsblk -no MOUNTPOINTS "$DISK" | grep -q .; then
  die "something on $DISK is mounted; this installer only works on a disk nothing is using. Nothing was changed."
fi
for line in "${DISKS[@]}"; do [[ ${line%%$'\t'*} == "$DISK_NAME" ]] && IFS=$'\t' read -r _ _ _ _ _ _ DISK_WAYS _ <<<"$line"; done
WAYS=(${DISK_WAYS//,/ })
if (( ${#WAYS[@]} > 1 )) || [[ ${WAYS[0]} == pick ]]; then
  say "  Ways to install on $DISK_NAME: ${WAYS[*]}"
  # Only a way that deletes nothing is ever the default: one that deletes is typed out, as in the window.
  SAFE_WAY=''
  for way in free blank; do [[ " ${WAYS[*]} " == *" $way "* ]] && SAFE_WAY=$way && break; done
  WAY_LIST=$(IFS=,; printf '%s' "${WAYS[*]}"); WAY_LIST=${WAY_LIST//,/, }
  while :; do
    ask MODE "How to install on $DISK_NAME ($WAY_LIST)" "$SAFE_WAY"
    [[ -n $MODE || -n ${ANSWER_MODE:-} ]] && break
    say "  Type one of: $WAY_LIST."
  done
else
  MODE=${WAYS[0]}
fi
# pick:<partition>+<partition>, as the window gives it; or pick, and then the partitions are asked for.
PICKED=()
if [[ $MODE == pick || $MODE == pick:* ]]; then
  if [[ $MODE == pick:* ]]; then
    IFS='+' read -ra PICKED <<<"${MODE#pick:}"
  else
    ask PICK "Partitions to install over, side by side (marked pick above; for example ${DISK_NAME}p17 ${DISK_NAME}p18)" ""
    read -ra PICKED <<<"${PICK//+/ }"
  fi
  MODE=pick
fi
[[ " ${WAYS[*]} " == *" $MODE "* ]] || die "$MODE isn't one of: ${WAYS[*]}. Nothing was changed."

# Deleting: the big warning, what exactly is lost, and DELETE typed to go on (asked again before writing, step 6).
confirm_delete() {
  say ""
  say "  ┏━━ WARNING: THIS DELETES DATA ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  while IFS= read -r line; do say "  ┃ $line"; done
  say "  ┃ There is no undo. Copy anything you want to keep somewhere else first."
  say "  ┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  ask DELETE "Type DELETE to delete it" ""
  [[ $DELETE == DELETE ]] || die "stopped; nothing was changed"
}
DELETED_PARTITIONS=()
# The systems on the picked partitions (from their os-release): their firmware boot entries go with them.
OS_IDS=()
if [[ $MODE == pick ]]; then
  PICK_LIST=$(partition_list "$DISK_NAME")
  region=$(PICK_LIST_GIVEN=$PICK_LIST pick_region "$DISK_NAME" "${PICKED[@]}" 2>&1) || die "$region. Nothing was changed."
  read -r FREE_START FREE_SECTORS <<<"$region"
  for part in "${PICKED[@]}"; do
    [[ $part == /dev/* ]] || part=/dev/$part
    DELETED_PARTITIONS+=("$part")
    id=$(os_of "$part" | cut -f1)
    [[ -n $id && $id != arch ]] && OS_IDS+=("$id")
  done
  # In the order they lie on the disk.
  mapfile -t DELETED_PARTITIONS < <(awk -F'\t' -v list=" ${DELETED_PARTITIONS[*]} " 'index(list, " " $1 " ") {print $1}' <<<"$PICK_LIST")
  # Their entries in the partition table as they are now, each with its own unique ID (uuid=): step 7 checks them
  # again, character for character, just before deleting, and deletes nothing if any has changed.
  PICK_SNAPSHOT=$( { sfdisk --dump "$DISK" 2>/dev/null || true; } | partition_lines |
    awk -v list=" ${DELETED_PARTITIONS[*]} " 'index(list, " " $1 " ")')
  (( $(grep -c . <<<"$PICK_SNAPSHOT") == ${#DELETED_PARTITIONS[@]} )) ||
    die "couldn't read the partition table entries of ${DELETED_PARTITIONS[*]}. Nothing was changed."
  WORKING=$(awk -F'\t' -v list=" ${DELETED_PARTITIONS[*]} " 'index(list, " " $1 " ") && $12 != "-" {print $1 " (" $12 ")"}' <<<"$PICK_LIST" | paste -sd, | sed 's/,/, /g')
  confirm_delete <<EOF
Install over these partitions on $DISK_NAME, side by side. Each is deleted, with everything in it:
$(awk -F'\t' -v list=" ${DELETED_PARTITIONS[*]} " 'index(list, " " $1 " ") {
    what = ($6 != "-" ? "\"" $6 "\"" : "") ($7 != "-" && $7 != $6 ? " (" $7 ")" : "")
    printf "    %s  %s  %s  %s%s\n", $1, $4, ($5 != "-" ? $5 : ""), what, ($10 != "-" ? ": " $10 : "")
    if ($13 != "-") printf "        %s\n", $13 }' <<<"$PICK_LIST")$([[ -n $WORKING ]] && echo "
THIS IS A WORKING INSTALL: the firmware starts it ($WORKING).")
The install gets $(( FREE_SECTORS * SECTOR / 1024**3 )) GiB: their space, with the unallocated space next to them.
Every other partition on $DISK_NAME stays exactly as it is. The firmware's boot entries that start from a deleted
EFI partition are removed$( (( ${#OS_IDS[@]} )) && echo ", and those of the system on them (\\EFI\\${OS_IDS[0]}\\; its files in another EFI partition stay, unused)").
EOF
  if [[ -n $WORKING ]]; then
    ask DELETE_WORKING "A working install is among them. Type WORKING to delete it too" ""
    [[ $DELETE_WORKING == WORKING ]] || die "stopped; nothing was changed"
  fi
elif [[ $MODE == erase ]]; then
  WINDOWS_ON_DISK=$(windows_partitions "$DISK_NAME")
  [[ -z $(not_erasable "$DISK_NAME") ]] || die "$DISK_NAME can't be erased: $(not_erasable "$DISK_NAME"). Nothing was changed."
  mapfile -t DELETED_PARTITIONS < <(partitions_of "$DISK_NAME" | cut -f1)
  confirm_delete <<EOF
Erase the whole disk $DISK_NAME ($(lsblk -dno SIZE "$DISK" | tr -d ' ') $(lsblk -dno MODEL "$DISK" | sed 's/ *$//')): every partition on it is deleted,
with everything in them:
$(lsblk -no NAME,SIZE,FSTYPE,PARTLABEL "$DISK" | tail -n +2 | sed 's/^/    /')$([[ -n $WINDOWS_ON_DISK ]] && echo "
WINDOWS IS DELETED TOO: $WINDOWS_ON_DISK. Only the laptop maker's recovery media puts it back.")
EOF
  ask ERASE_NAME "To be sure: type the disk's name, $DISK_NAME" ""
  [[ $ERASE_NAME == "$DISK_NAME" ]] || die "stopped; nothing was changed"
fi

DISK_BLANK=no
[[ $MODE == blank || $MODE == erase ]] && DISK_BLANK=yes
if [[ $MODE == pick ]]; then
  :   # the region of the picked partitions (and the unallocated space next to them), from above
elif [[ $DISK_BLANK == yes ]]; then
  [[ $MODE == blank ]] && say "  $DISK is blank. A laptop's own disk never is: if this is one, stop here and restore the maker's recovery" &&
    say "  image first (on Snapdragon it puts back the firmware's partitions too)."
  # A new GPT table's usable area, as sfdisk lays it out: from 1 MiB to 33 sectors before the end.
  FREE_START=$(( 1024 * 1024 / SECTOR ))
  FREE_SECTORS=$(( $(cat "/sys/block/$DISK_NAME/size") * 512 / SECTOR - FREE_START - 33 ))
else
  read -r FREE_START FREE_SECTORS < <(largest_free "$DISK")
fi
# Both new partitions start on a 1 MiB boundary, inside the free region, and the root ends at its end (rounded down).
MIB=$(( 1024 * 1024 / SECTOR ))
EFI_START=$(( (FREE_START + MIB - 1) / MIB * MIB ))
EFI_SECTORS=$(( 2048 * MIB ))                                  # 2 GiB: boot images with device trees are large
ROOT_START=$(( EFI_START + EFI_SECTORS ))
ROOT_SECTORS=$(( (FREE_START + FREE_SECTORS - ROOT_START) / MIB * MIB ))
(( ROOT_SECTORS * SECTOR >= (MIN_GIB - 2) * 1024**3 )) || die "the unallocated space is too small once aligned. Nothing was changed."

ask ENCRYPT "Encrypt the new system (asks a passphrase at every boot)" yes
ask NEW_HOSTNAME "Computer name (letters, digits and -)" ""
until [[ $NEW_HOSTNAME =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]; do
  [[ -n ${ANSWER_NEW_HOSTNAME:-} ]] && die "the computer name is letters, digits and - (not first or last)"
  ask NEW_HOSTNAME "Computer name (letters, digits and -)" ""
done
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
# Jigs, the app that opens at the first login, comes on the stick (packages/), built from its source.
APP_PACKAGES=()
for package in "$here"/packages/jigs-*.pkg.tar.zst; do [[ -f $package ]] && APP_PACKAGES+=("$package"); done
if (( ${#APP_PACKAGES[@]} )); then
  say "  Then from this stick: $(basename "${APP_PACKAGES[0]}"), Jigs. It opens once at the first login to"
  say "  add apps; built from github.com/thinhammer/jigs, not signed by a repo (its checksum is shown when it goes in)."
fi
printf '%s\n' "  The full list:" "$FULL_LIST" >>"$LOG"
[[ $GUI == 1 ]] && ANSWER_READ_LIST=no
ask READ_LIST "Read the full list of $total packages first? (q to come back)" no
[[ $READ_LIST == yes ]] && less -FX <<<"$FULL_LIST"
say ""
# Packages both publish: Arch Linux ARM's build is used, because its repos are listed first.
both=$(comm -12 <(plan_pacman -Sl omarchy | awk '{print $2}' | sort) <(plan_pacman -Sl core extra alarm | awk '{print $2}' | sort))
say "  $(wc -l <<<"$both") packages are in both Arch Linux ARM and [omarchy] (Chromium, Firefox, expat...): this system"
say "  takes Arch Linux ARM's build of them, now and in later installs$([[ " ${ALL[*]} " == *" omarchy/alsa-ucm-conf "* ]] && echo ", except alsa-ucm-conf as above")."
say ""
if [[ $MODE == blank ]]; then
  say "  $DISK is blank: it gets an empty GPT partition table first, then the two partitions."
elif [[ $MODE == erase ]]; then
  say "  $DISK IS ERASED: every partition on it is deleted, then it gets a new, empty GPT partition table:"
  lsblk -o NAME,SIZE,FSTYPE,PARTLABEL "$DISK" | sed 's/^/    DELETED  /'
  [[ -n ${WINDOWS_ON_DISK:-} ]] && say "  WINDOWS IS DELETED TOO: $WINDOWS_ON_DISK."
elif [[ $MODE == pick ]]; then
  say "  $DISK now. DELETED: ${DELETED_PARTITIONS[*]}; every other partition stays as it is:"
  lsblk -o NAME,SIZE,FSTYPE,PARTLABEL "$DISK" | sed 's/^/    /'
  say "  The firmware's boot entries for a deleted EFI partition$( (( ${#OS_IDS[@]} )) && echo " and for \\EFI\\${OS_IDS[0]}\\") are removed too."
else
  say "  $DISK now (all of this stays as it is):"
  lsblk -o NAME,SIZE,FSTYPE,PARTLABEL "$DISK" | sed 's/^/    /'
fi
say "  Added in $(case $MODE in pick) echo "the space ${DELETED_PARTITIONS[*]} used, with the unallocated space next to them" ;; *) echo "its unallocated space" ;; esac):"
say "    BOOTAARCH_EFI   $(( EFI_SECTORS * SECTOR / 1024**3 )) GiB  new EFI partition (FAT32): Limine and the boot images. Windows' EFI partition is not touched."
say "    BOOTAARCH_ROOT  $(( ROOT_SECTORS * SECTOR / 1024**3 )) GiB  $([[ $ENCRYPT == yes ]] && echo 'LUKS2 encrypted, then ')btrfs: subvolumes @ (/), @home, @log, @pkg"
say "  The firmware gets a boot entry named \"Limine\" (the boot menu that starts bootaarch), added last: whatever starts first today still does,"
say "  and the setting LoaderFeatures, so the boot image never writes to Windows' EFI partition (step 11 explains)."
if [[ -n ${ANSWER_CONFIRM:-} ]]; then
  answer=$ANSWER_CONFIRM
  say "  Confirmed in the installer window."
else
  if (( ${#DELETED_PARTITIONS[@]} )); then
    read -rp "  Last chance: type INSTALL to delete what's listed above, add the partitions and install: " answer
  else
    read -rp "  Type INSTALL to add the partitions and install: " answer
  fi
fi
[[ $answer == INSTALL ]] || die "stopped; nothing was changed"

# ── 7. Add the partitions ──────────────────────────────────────────────────────────────────────────────────────

step "7. Add two partitions in the unallocated space of $DISK"
# The firmware boot entries that start from a given EFI partition (by its partition UUID): removed with it, so the
# boot menu doesn't keep entries for a system that's gone.
remove_boot_entries() {
  local uuid entry
  for uuid in "$@"; do
    [[ -n $uuid ]] || continue
    for entry in $(efibootmgr 2>/dev/null | grep -i "$uuid" | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\).*/\1/p'); do
      run efibootmgr --quiet --bootnum "$entry" --delete-bootnum
    done
  done
}
if (( ${#DELETED_PARTITIONS[@]} )); then
  # Saved first: the table as it was, with what's about to be deleted.
  TABLE_BEFORE_DELETE=$(sfdisk --dump "$DISK" 2>/dev/null || true)
  printf '%s\n' "$TABLE_BEFORE_DELETE" >/tmp/partition-table-before-delete.txt
  say "  The partition table before deleting, saved to /tmp/partition-table-before-delete.txt:"
  sed 's/^/    /' <<<"$TABLE_BEFORE_DELETE"
  if [[ $MODE == pick ]]; then
    # The second check, on its own: the picked partitions' entries are still exactly what you confirmed (the same
    # unique IDs, starts, sizes, types and names), they are still pickable, and they still free the same space.
    say "  Checking the picked partitions again before deleting them:"
    while read -r line; do
      grep -qxF -- "$line" <<<"$TABLE_BEFORE_DELETE" || die "${line%% *} changed since you picked it: $line. Nothing was changed."
      say "    unchanged: $line"
    done <<<"$PICK_SNAPSHOT"
    region=$(pick_region "$DISK_NAME" "${DELETED_PARTITIONS[@]}" 2>&1) || die "$region. Nothing was changed."
    [[ $region == "$FREE_START $FREE_SECTORS" ]] || die "the picked partitions no longer free the same space ($region, was $FREE_START $FREE_SECTORS). Nothing was changed."
    say "    still pickable, side by side, the same $(( FREE_SECTORS * SECTOR / 1024**3 )) GiB."
  fi
  # Nothing on the deleted partitions may be in use: an unlocked encrypted partition counts.
  for part in "${DELETED_PARTITIONS[@]}"; do
    lsblk -no MOUNTPOINTS,TYPE "$part" | grep -qE '/|crypt' && die "$part is in use (mounted or unlocked). Nothing was changed."
  done
  OLD_EFI_UUIDS=$(partitions_of "$DISK_NAME" | awk -F'\t' -v list=" ${DELETED_PARTITIONS[*]} " \
    'toupper($4) == "C12A7328-F81F-11D2-BA4B-00A0C93EC93B" && index(list, " " $1 " ") {print $6}')
  for part in "${DELETED_PARTITIONS[@]}"; do run wipefs --all --quiet "$part"; done
  if [[ $MODE == erase ]]; then
    run wipefs --all --quiet "$DISK"
  else
    # By number, from the entries just checked (so each number is the partition with the unique ID you confirmed).
    printf '  \033[36m$ sfdisk --delete %s %s\033[0m\n' "$DISK" "${DELETED_PARTITIONS[*]##*[!0-9]}"
    if [[ $DRY_RUN != 1 ]]; then
      for part in "${DELETED_PARTITIONS[@]}"; do sfdisk --quiet --delete "$DISK" "${part##*[!0-9]}"; done
    fi
  fi
  [[ $DRY_RUN == 1 ]] || { partprobe "$DISK" 2>/dev/null || true; udevadm settle; }
  remove_boot_entries $OLD_EFI_UUIDS
  # The deleted system's own boot entries, which start its loader from an EFI partition that stays (Windows'): by
  # the folder its distribution installs to, \EFI\<its os-release ID>\. Its files there stay, unused.
  for id in "${OS_IDS[@]}"; do
    for entry in $(efibootmgr 2>/dev/null | grep -iF "\\EFI\\$id\\" | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\).*/\1/p'); do
      run efibootmgr --quiet --bootnum "$entry" --delete-bootnum
    done
  done
  if [[ $MODE == pick && $DRY_RUN != 1 ]]; then
    # Every other entry is still there, character for character.
    AFTER_DELETE=$(sfdisk --dump "$DISK")
    while read -r line; do
      [[ " ${DELETED_PARTITIONS[*]} " == *" ${line%% *} "* ]] && continue
      grep -qxF -- "$line" <<<"$AFTER_DELETE" || die "CHANGED: $line (see /tmp/partition-table-before-delete.txt)"
    done < <(partition_lines <<<"$TABLE_BEFORE_DELETE")
    # And the unique IDs deleted are exactly the picked ones.
    while read -r line; do
      [[ $line =~ uuid=([0-9A-Fa-f-]+) ]] || die "no unique ID in: $line"
      grep -qiF -- "${BASH_REMATCH[1]}" <<<"$AFTER_DELETE" && die "${line%% *} (uuid ${BASH_REMATCH[1]}) is still there"
    done <<<"$PICK_SNAPSHOT"
    say "  Deleted ${DELETED_PARTITIONS[*]} (the unique IDs you confirmed); every other partition is unchanged."
  fi
fi
if [[ $DISK_BLANK == yes ]]; then
  # Checked again just before writing: still nothing on it.
  [[ $DRY_RUN == 1 && $MODE == erase ]] || is_blank "$DISK_NAME" || die "$DISK isn't blank any more. Nothing was changed."
  say "  An empty GPT partition table on the $([[ $MODE == erase ]] && echo erased || echo blank) disk:"
  printf '  \033[36m$ sfdisk --label gpt %s\033[0m\n' "$DISK"
  [[ $DRY_RUN == 1 ]] || { sfdisk --quiet "$DISK" <<<'label: gpt'; partprobe "$DISK" 2>/dev/null || true; udevadm settle; }
fi
BEFORE=$(sfdisk --dump "$DISK" 2>/dev/null || true)
say "  The partition table before, saved to /tmp/partition-table-before.txt (copied into the new system at the end):"
printf '%s\n' "$BEFORE" | tee /tmp/partition-table-before.txt | sed 's/^/    /'
NEW_PARTITIONS=()
# If anything fails from here on, remove only the partitions this run added, and leave the rest as they were.
rollback() {
  local status=$? number
  [[ -n ${1:-} ]] && status=$1     # from die
  # set -E passes this trap into $( ) and <( ) subshells too: there, only pass the failure on. The script itself then
  # fails (or not) on the result, and rolls back once, here in the main shell.
  [[ $BASHPID == "$$" ]] || exit "$status"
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
# die (the downloads failing three times, say) and the window closing roll back too: a failed install left its two
# partitions behind on the A16 (2026-12-13), which the next run then couldn't offer.
ROLLBACK_ARMED=yes
trap 'die "stopped (the installer was closed or interrupted)"' INT TERM HUP
say "  New entries, appended to the table (sfdisk --append adds; it never rewrites existing entries):"
NEW_TABLE="start=$EFI_START, size=$EFI_SECTORS, type=U, name=BOOTAARCH_EFI
start=$ROOT_START, size=$ROOT_SECTORS, type=L, name=BOOTAARCH_ROOT"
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
  done < <(partition_lines <<<"$BEFORE")
  mapfile -t NEW_PARTITIONS < <(comm -13 <(partition_lines <<<"$BEFORE" | sort) <(partition_lines <<<"$AFTER" | sort) | awk '{print $1}')
  (( ${#NEW_PARTITIONS[@]} == 2 )) || { say "  expected 2 new partitions, found ${#NEW_PARTITIONS[@]}"; false; }
  new_lines=$(comm -13 <(partition_lines <<<"$BEFORE" | sort) <(partition_lines <<<"$AFTER" | sort))
  EFI_DEV=$(grep -F 'name="BOOTAARCH_EFI"' <<<"$new_lines" | awk '{print $1}')
  ROOT_PART=$(grep -F 'name="BOOTAARCH_ROOT"' <<<"$new_lines" | awk '{print $1}')
  [[ " ${NEW_PARTITIONS[*]} " == *" $EFI_DEV "* && " ${NEW_PARTITIONS[*]} " == *" $ROOT_PART "* ]] ||
    { say "  the new partitions aren't the ones named BOOTAARCH_EFI and BOOTAARCH_ROOT"; false; }
  [[ -b $EFI_DEV && -b $ROOT_PART ]] || { say "  $EFI_DEV or $ROOT_PART didn't appear"; false; }
  say "  Every existing partition is unchanged. New: $EFI_DEV (BOOTAARCH_EFI), $ROOT_PART (BOOTAARCH_ROOT)."
fi

step "Format the two new partitions"
run mkfs.fat -F 32 -n BOOTAA_EFI "$EFI_DEV"   # FAT labels hold 11 characters
ROOT_DEV=$ROOT_PART
if [[ $ENCRYPT == yes ]]; then
  if [[ -n $PASSPHRASE ]]; then
    # From the installer window, through a pipe: printf is part of bash, so the passphrase is in no command line.
    say "  The disk passphrase from the installer window goes to cryptsetup through a pipe (--key-file=-)."
    printf '  \033[36m$ cryptsetup luksFormat --type luks2 --label BOOTAARCH_ROOT --batch-mode --key-file=- %s\033[0m\n' "$ROOT_PART"
    [[ $DRY_RUN == 1 ]] || printf '%s' "$PASSPHRASE" |
      cryptsetup luksFormat --type luks2 --label BOOTAARCH_ROOT --batch-mode --key-file=- "$ROOT_PART"
    printf '  \033[36m$ cryptsetup open --allow-discards --persistent --key-file=- %s %s\033[0m\n' "$ROOT_PART" "$MAPPER"
    [[ $DRY_RUN == 1 ]] || printf '%s' "$PASSPHRASE" |
      cryptsetup open --allow-discards --persistent --key-file=- "$ROOT_PART" "$MAPPER"
  else
    say "  Choose the disk passphrase (asked at every boot):"
    run cryptsetup luksFormat --type luks2 --label BOOTAARCH_ROOT "$ROOT_PART"
    run cryptsetup open --allow-discards --persistent "$ROOT_PART" "$MAPPER"
  fi
  ROOT_DEV=/dev/mapper/$MAPPER
fi
run mkfs.btrfs -f -L bootaarch "$ROOT_DEV"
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
  write "$TARGET/etc/mkinitcpio.conf.d/10-bootaarch.conf" <<'EOF'
# Written by bootaarch's install.sh: Arch's default hooks, plus sd-encrypt to unlock the disk at boot.
# plymouth, after kms, draws the passphrase prompt on the screen. Without it the prompt goes to the kernel's main
# console, which in a virtual machine with a serial port is that port: the screen stayed blank (2026-12-13). The
# same as the Zenbook A16's settings (models/asus-zenbook-a16), where the text console froze with no prompt.
HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole plymouth block sd-encrypt sd-luks-idle-poweroff filesystems fsck)
EOF
else
  ROOT_OPTIONS="root=UUID=$(blkid -s UUID -o value "$ROOT_DEV" || echo DRY-RUN)"
fi
# In a virtual machine, its display driver goes into the initramfs whatever the install saw: without it the screen
# stays off until the root is unlocked ("Display output is not active"), and Plymouth's prompt falls back to the
# serial console, where nobody types (found by the VM test, 2026-12-13). The initramfs only takes drivers for the
# hardware it sees, and the screen the install ran on may not be the one the system starts with.
if systemd-detect-virt --quiet --vm; then
  write "$TARGET/etc/mkinitcpio.conf.d/11-bootaarch-vm.conf" <<'EOF'
# Written by bootaarch's install.sh: a virtual machine's display driver, so the passphrase prompt is on screen.
MODULES+=(virtio_gpu)
EOF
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
# Limine's menu: "bootaarch" for the kernel's entry, not the kernel package's name (files/85-bootaarch-entry-names).
run install -Dm755 "$here/files/85-bootaarch-entry-names" "$TARGET/etc/boot/hooks/post.d/85-bootaarch-entry-names"
write "$TARGET/etc/limine-entry-tool.d/00-bootaarch.conf" <<EOF
# Written by bootaarch's install.sh.
TARGET_OS_NAME="bootaarch"
ESP_PATH="/boot"
ENABLE_UKI=yes
CUSTOM_UKI_NAME="bootaarch"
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
if [[ $ENCRYPT == yes && $INITRAMFS == systemd ]]; then   # a laptop's own settings (busybox) carry their own
  write "$TARGET/etc/limine-entry-tool.d/01-bootaarch-splash.conf" <<'EOF'
# Written by bootaarch's install.sh: Plymouth draws the disk passphrase prompt (mkinitcpio.conf.d). To see the
# text console for one boot, press e on the Limine entry and delete "quiet splash".
# plymouth.ignore-serial-consoles: with a serial console (a VM's, or a board's SPCR), Plymouth otherwise shows the
# prompt only there and leaves the screen at "Display output is not active" (VM test, 2026-12-13). On a laptop with
# no serial console it changes nothing.
KERNEL_CMDLINE[default]+=" quiet splash plymouth.ignore-serial-consoles"
EOF
fi
if [[ $MODEL != none ]]; then
  say "  Laptop settings from models/$MODEL/etc:"
  (cd "$here/models/$MODEL/etc" && find . -type f | sed 's|^\.|    /etc|')
  run cp -rT "$here/models/$MODEL/etc" "$TARGET/etc"
elif [[ $SNAPDRAGON == yes ]]; then
  # The boot image carries every laptop's device tree and systemd-stub picks this one, as on the live system.
  # A pacman hook writes the list again whenever linux-omarchy-dtbs changes.
  run install -Dm755 "$here/files/bootaarch-uki-conf" "$TARGET/usr/local/bin/bootaarch-uki-conf"
  run install -Dm644 "$here/files/05-bootaarch-uki-conf.hook" "$TARGET/etc/pacman.d/hooks/05-bootaarch-uki-conf.hook"
  if grep -zFqx 'asus,vivobook-s15-x1p4' /sys/firmware/devicetree/base/compatible; then
    vivobook_audio="$TARGET/usr/local/share/bootaarch/vivobook-s15-audio"
    run install -Dm755 "$here/files/vivobook-s15-audio/apply" "$vivobook_audio/apply"
    run install -Dm644 "$here/files/vivobook-s15-audio/audio.dtso" "$vivobook_audio/audio.dtso"
    run install -Dm644 "$here/files/vivobook-s15-audio/LICENSE" "$vivobook_audio/LICENSE"
  fi
fi
write "$TARGET/etc/systemd/zram-generator.conf" <"$here/files/zram-generator.conf"
if [[ $SNAPDRAGON == yes ]]; then
  say "  Snapdragon fixes, from Omarchy's setup for every Snapdragon laptop (files/snapdragon):"
  sd=$here/files/snapdragon
  write "$TARGET/etc/mkinitcpio.conf.d/20-snapdragon-platform.conf" <"$sd/20-snapdragon-platform.conf"
  [[ $SOC == x1 ]] && write "$TARGET/etc/mkinitcpio.conf.d/21-snapdragon-display.conf" <"$sd/21-snapdragon-x1-display.conf"
  [[ $SOC == x2 ]] && write "$TARGET/etc/mkinitcpio.conf.d/21-snapdragon-display.conf" <"$sd/21-snapdragon-x2-display.conf"
  # This laptop's own: the modules the live system runs its keyboard, touchpad and screen with, found by walking from
  # each input device and display up its parent devices and their suppliers (pin control, I2C controller, power
  # domains...). The passphrase prompt needs exactly these, on any laptop, listed or not. Sound is left out: its
  # drivers need the audio DSP, which isn't running yet at the prompt.
  module_of() { [[ -e $1/driver/module ]] && basename "$(readlink -f "$1/driver/module")"; return 0; }
  modules_behind() {
    local d s
    d=$(readlink -f "$1" 2>/dev/null) || return 0
    while [[ $d == /sys/devices/* ]]; do
      module_of "$d"
      for s in "$d"/supplier:*; do [[ -e $s/supplier ]] && module_of "$(readlink -f "$s/supplier")"; done
      d=${d%/*}
    done
  }
  mapfile -t THIS_LAPTOP < <({ for d in /sys/class/input/input* /sys/class/drm/card[0-9]; do modules_behind "$d/device"; done; } |
    grep -vE '^(snd|q6|soundwire|apr|qcom_q6v5)' | sort -u)
  if (( ${#THIS_LAPTOP[@]} )); then
    write "$TARGET/etc/mkinitcpio.conf.d/25-bootaarch-this-laptop.conf" <<EOF
# Written by bootaarch's install.sh: the modules this laptop's keyboard, touchpad and screen ran on in the live
# system, so the disk passphrase prompt works (a Vivobook S15's took no keys without i2c-hid-of, 2026-12-13).
# The ? skips one the kernel builds in or no longer has.
MODULES+=($(printf '%s? ' "${THIS_LAPTOP[@]}" | sed 's/ $//'))
EOF
  fi
  write "$TARGET/etc/systemd/system.conf.d/60-snapdragon-reboot-watchdog.conf" <"$sd/60-snapdragon-reboot-watchdog.conf"
  write "$TARGET/etc/skel/.config/chromium-flags.conf" <"$sd/chromium-flags.conf"
  [[ $ADSP_NOFW == yes ]] && write "$TARGET/etc/modprobe.d/snapdragon-adsp-nofw.conf" <"$sd/snapdragon-adsp-nofw.conf"
  # Keep display and I/O resources on until their drivers load; no pointer authentication; don't wait for a TPM
  # these laptops don't expose; translate device memory access (Omarchy's kernel-params.sh).
  write "$TARGET/etc/limine-entry-tool.d/05-snapdragon.conf" <<'EOF'
# Written by bootaarch's install.sh: Omarchy's kernel options for Snapdragon laptops (kernel-params.sh).
KERNEL_CMDLINE[default]+=" clk_ignore_unused pd_ignore_unused arm64.nopauth systemd.tpm2_wait=0 iommu.passthrough=0"
EOF
fi
write "$TARGET/etc/hostname" <<<"$NEW_HOSTNAME"
# The system's own name (Plasma's About page, the console's login banner): bootaarch, not the distribution's. No package
# owns /etc/os-release (systemd links it to /usr/lib/os-release only where it's missing), so updates leave it.
run rm -f "$TARGET/etc/os-release"
write "$TARGET/etc/os-release" <"$here/files/os-release"
write "$TARGET/etc/vconsole.conf" <<<"KEYMAP=us"
pause

step "9. Download and install the packages"

# The S15 X1P-42-100's packaged ADSP pair can fail authentication, leaving battery readings unavailable.
# Download the verified replacement from ASUS without accessing the Windows volume.
install_vivobook_adsp() (
  local firmware="$TARGET/usr/lib/firmware/qcom/x1p42100/ASUSTeK/vivobook-s15"
  local override="$TARGET/usr/lib/firmware/updates/qcom/x1p42100/ASUSTeK/vivobook-s15"
  local dtb_hash image_hash
  dtb_hash=fa362e5079f69e3cfded06e7031263c5b8262dcb71e8fee13cabf96c4e388c6a
  image_hash=83898a0ed9153af212dc8d62383bccd4839ad5827f8f92ea123671ceee2ca205

  # Apply only when the installed package supplies the pair that failed on this machine.
  local packaged_dtb packaged_image
  packaged_dtb=$(xz -dc "$firmware/adsp_dtbs.elf.xz" 2>/dev/null | sha256sum) || return 0
  packaged_image=$(xz -dc "$firmware/qcadsp8380.mbn.xz" 2>/dev/null | sha256sum) || return 0
  [[ $packaged_dtb == "e251321b394b41ae9ff79af254805aca8f5f0204907a57254976008f340d96c6  -" &&
     $packaged_image == "d8e2d3d5403f5da9e2f5194e26920e45bfa77d93fe71fdb742c4976bf13a05f7  -" ]] || return 0
  [[ ! -e $firmware/adsp_dtbs.elf && ! -e $firmware/adsp_dtbs.elf.zst &&
     ! -e $firmware/qcadsp8380.mbn && ! -e $firmware/qcadsp8380.mbn.zst &&
     ! -e $override ]] || return 0

  local archive_hash=fc30c41c0eea270e40b2f1deadf765b4a613ca155059a90d35d107ffce5d72cb
  local url=https://dlcdnets.asus.com/pub/ASUS/nb/Image/Driver/DriverPackage/52920/SOCPackage_forWebSite_Qualcomm_Z_V1.319.8800.0_52920.exe
  local member=QualcommBSP/Subsystem/qcsubsys_ext_adsp8380
  local work stage=''
  command -v 7z >/dev/null || { say "  7z is required to extract the ASUS package."; return 1; }
  work=$(mktemp -d /tmp/bootaarch-asus.XXXXXXXX) || return 1
  trap 'rm -rf -- "$work"; if [[ -n $stage ]]; then rm -rf -- "$stage"; fi' EXIT

  say "  Downloading the ASUS S5507QA board support package (369 MiB) for battery reporting."
  curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
    --connect-timeout 15 --max-time 900 --retry 2 --retry-max-time 900 \
    --output "$work/asus.exe" "$url" || return 1
  (cd "$work" && printf '%s  asus.exe\n' "$archive_hash" | sha256sum --check) || return 1
  7z x -bd -y "-o$work" "$work/asus.exe" "$member/adsp_dtbs.elf" "$member/qcadsp8380.mbn" || return 1
  (cd "$work/$member" && printf '%s  %s\n' "$dtb_hash" adsp_dtbs.elf "$image_hash" qcadsp8380.mbn |
    sha256sum --check) || return 1

  # Publish both files together so a partial copy cannot override only one.
  install -d "$(dirname "$override")" || return 1
  stage=$(mktemp -d "$(dirname "$override")/.vivobook-s15.XXXXXXXX") || return 1
  install -m 644 "$work/$member/adsp_dtbs.elf" "$work/$member/qcadsp8380.mbn" "$stage" || return 1
  chmod 755 "$stage" || return 1
  mv -T -- "$stage" "$override" || return 1
  stage=''
  say "  Installed the verified Vivobook S15 ADSP firmware from ASUS."
)

# -c: use packages already on the stick (pacman verifies their signatures like downloaded ones).
# --disable-download-timeout: pacman otherwise gives up on a server that stalls for 10 seconds, which stopped an S15
# install at pkgs.omarchy.org (2026-12-13). A failed try keeps what it downloaded, so the next only gets the rest.
for try in 1 2 3; do
  run pacstrap -c -M -C "$WORK/pacman.conf" -K "$TARGET" "${ALL[@]}" --disable-download-timeout && break
  (( try < 3 )) || die "Downloading the packages failed 3 times; the error is just above. Check the network, then restart and run the installer again."
  say "  The download failed (try $try of 3); trying again in 10 seconds."
  sleep 10
done
if grep -zFqx 'asus,vivobook-s15-x1p4' /sys/firmware/devicetree/base/compatible 2>/dev/null; then
  say "  Check whether this Vivobook S15 needs an ADSP firmware update from ASUS."
  run install_vivobook_adsp || say "  Could not import the Vivobook S15 ADSP firmware. Battery readings may be unavailable."
fi
# Jigs, from the stick: it opens at the first login to add apps. Built from github.com/thinhammer/jigs by
# tools/build-jigs.sh; not from a signed repo, so its file name and checksum are shown here first.
for package in "${APP_PACKAGES[@]}"; do
  say "  $(basename "$package")  sha256 $(sha256sum "$package" | cut -c1-16)…"
  run pacman --config "$WORK/pacman.conf" --root "$TARGET" --cachedir "$TARGET/var/cache/pacman/pkg" \
    --noconfirm --needed -U "$package"
done
write "$TARGET/etc/pacman.d/mirrorlist" <<<"Server = $MIRROR"
write "$TARGET/etc/pacman.conf" < <(sed -e "s|$WORK/mirrorlist|/etc/pacman.d/mirrorlist|" -e '/^HookDir = /d' -e '/^CacheDir = /d' -e '/^GPGDir = /d' "$WORK/pacman.conf")

# ── 10. Settings inside the new system ─────────────────────────────────────────────────────────────────────────

step "10. Settings inside the new system"
[[ $DRY_RUN == 1 ]] || genfstab -U "$TARGET" | sed 's/,subvolid=[0-9]*//' >"$TARGET/etc/fstab"
say "  /etc/fstab written by genfstab"
chroot_run() { run arch-chroot "$TARGET" "$@"; }
chroot_run ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
# The hardware clock, set from the system clock: only a nicety, so it never stops the install. The live system on the
# A16 has no /dev/rtc ("ioctl(RTC_SET_TIME) to /dev/rtc failed: No such device", 2026-12-13); the installed system
# does, and keeps it in step itself (systemd-timesyncd).
if [[ -e /dev/rtc || -e /dev/rtc0 ]]; then
  chroot_run hwclock --systohc || say "  Couldn't set the hardware clock; the new system sets it once it has the time."
else
  say "  No hardware clock device in the live system: not set now; the new system sets it once it has the time."
fi
chroot_run sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
chroot_run locale-gen
write "$TARGET/etc/locale.conf" <<<"LANG=en_US.UTF-8"
chroot_run pacman-key --init
chroot_run pacman-key --populate archlinuxarm omarchy
chroot_run useradd -m -G wheel -s /bin/bash "$NEW_USER"
write "$TARGET/etc/sudoers.d/10-wheel" <<<"%wheel ALL=(ALL:ALL) ALL"
run chmod 0440 "$TARGET/etc/sudoers.d/10-wheel"
chroot_run systemctl enable NetworkManager systemd-timesyncd fstrim.timer sddm bluetooth
if [[ -n $USER_PASSWORD ]]; then
  say "  The password for $NEW_USER from the installer window goes to chpasswd through a pipe (root stays locked; use sudo)."
  printf '  \033[36m$ arch-chroot %s chpasswd\033[0m\n' "$TARGET"
  [[ $DRY_RUN == 1 ]] || printf '%s:%s\n' "$NEW_USER" "$USER_PASSWORD" | arch-chroot "$TARGET" chpasswd
else
  say "  Password for $NEW_USER (root stays locked; use sudo):"
  chroot_run passwd "$NEW_USER"
fi
chroot_run passwd -l root
# The boot splash and passphrase prompt (set before step 11 builds the boot image): bootaarch, Plymouth's bgrt (the
# laptop maker's logo from the firmware, where it gives one, and a spinner) without the Arch logo the plymouth package
# ships as its watermark. Neither breeze-plymouth ("Arch Linux ARM" built into its splash) nor bgrt as it comes.
# files/plymouth/: the theme's maker, and a pacman hook that remakes it after each plymouth update.
run install -Dm755 "$here/files/plymouth/bootaarch-plymouth-theme" "$TARGET/usr/local/lib/bootaarch/bootaarch-plymouth-theme"
run install -Dm644 "$here/files/plymouth/85-bootaarch-plymouth.hook" "$TARGET/etc/pacman.d/hooks/85-bootaarch-plymouth.hook"
chroot_run /usr/local/lib/bootaarch/bootaarch-plymouth-theme
chroot_run plymouth-set-default-theme bootaarch

step "11. Boot image and Limine"
[[ $SNAPDRAGON == yes && $MODEL == none ]] && chroot_run /usr/local/bin/bootaarch-uki-conf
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
trap - ERR INT TERM HUP
ROLLBACK_ARMED=no
[[ $DRY_RUN == 1 ]] || cp /tmp/partition-table-before.txt "$TARGET/var/log/partition-table-before-bootaarch.txt"

# ── Done ───────────────────────────────────────────────────────────────────────────────────────────────────────

step "Done"
[[ $DRY_RUN == 1 ]] || cp "$LOG" "$TARGET/var/log/bootaarch-install.log"
cat <<EOF
  Installed $(case $MODE in pick) echo "where ${DELETED_PARTITIONS[*]} were, on $DISK" ;; erase) echo "on the erased disk $DISK" ;; blank) echo "on the blank disk $DISK" ;; *) echo "in the unallocated space of $DISK" ;; esac). Take out the USB stick and restart.
  Pick "Limine" in the firmware's boot menu; whatever started first before still does.

  How updates work on this system, honestly:
    sudo pacman -Syu updates everything at once: [omarchy] ($CHANNEL), then Arch Linux ARM ($ARM_SOURCE).
    When both have a package, Omarchy's build is used (the list in step 6).
    Never update only some packages (pacman -Sy then -S one package): the system doesn't support partial updates.
    The kernel is linux-omarchy. A kernel update rebuilds the boot image automatically (limine-mkinitcpio-hook).

  After the restart: Plasma's login screen. Log in as $NEW_USER; Wi-Fi is in the panel's network icon.
  This install's log: /var/log/bootaarch-install.log
EOF
