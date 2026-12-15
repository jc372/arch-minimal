#!/usr/bin/env bash
# hardware-report.sh: gathers what a hardware report for docs/hardware.md needs, from a running Snapdragon laptop.
#
# It only reads. It prints a Markdown report, then a link that opens a new GitHub issue with the report filled in.
# You check what it found, and add what it can't test itself (suspend, external displays, the webcam picture...).
#
# Left out on purpose: serial numbers, UUIDs, MAC and IP addresses, host and user names, network names.
#
#   bash tools/hardware-report.sh            # the report and the issue link
#   bash tools/hardware-report.sh --no-link  # the report only

set -uo pipefail
REPO=jc372/arch-minimal

read_dt() { [[ -r $1 ]] && tr '\0' '\n' <"$1"; }
dmi()     { local v; v=$(cat "/sys/class/dmi/id/$1" 2>/dev/null) && [[ -n $v ]] && echo "$v"; }
have()    { command -v "$1" >/dev/null 2>&1; }

# ── The laptop ──────────────────────────────────────────────────────────────────────────────────────────────────
compat=$(read_dt /proc/device-tree/compatible)
board=$(sed -n 1p <<<"$compat")                     # e.g. asus,zenbook-a16-ux3607oa
soc_dt=$(grep -m1 '^qcom,' <<<"$compat")            # e.g. qcom,glymur, qcom,x1e80100, qcom,x1p42100
model=$(read_dt /proc/device-tree/model | head -1)
[[ -z $model ]] && model="$(dmi sys_vendor) $(dmi product_name)"
bios=$(dmi bios_version)

case $soc_dt in
  qcom,glymur)                soc="Snapdragon X2 Elite ($soc_dt)" ;;
  qcom,x1e80100|qcom,x1e78100) soc="Snapdragon X Elite ($soc_dt)" ;;
  qcom,x1p42100)              soc="Snapdragon X Plus ($soc_dt)" ;;
  qcom,x1p64100)              soc="Snapdragon X Plus ($soc_dt)" ;;
  qcom,sc8280xp)              soc="Snapdragon 8cx Gen 3 ($soc_dt)" ;;
  "")                         soc="unknown (no qcom, device tree: not a Snapdragon laptop, or booted with ACPI)" ;;
  *)                          soc="$soc_dt" ;;
esac

# ── The system ──────────────────────────────────────────────────────────────────────────────────────────────────
os=$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-$NAME}")
kernel=$(uname -r)
desktop=${XDG_CURRENT_DESKTOP:-unknown}
have plasmashell && desktop="$desktop, $(plasmashell --version 2>/dev/null)"
session=${XDG_SESSION_TYPE:-unknown}

# arch-minimal writes the channel into pacman.conf and the Arch Linux ARM source into the mirrorlist.
channel=$(sed -n 's|^Server *= *https://pkgs.omarchy.org/\([a-z]*\)/.*|\1|p' /etc/pacman.conf 2>/dev/null | head -1)
mirror=$(grep -m1 '^Server' /etc/pacman.d/mirrorlist 2>/dev/null)
case $mirror in
  *omarchy.org*) source="Omarchy snapshot" ;;
  *archlinuxarm.org*) source="Arch Linux ARM mirrors" ;;
  "") source="unknown" ;;
  *) source="other mirror" ;;
esac
install="${channel:-no [omarchy] repo} channel, $source"

# ── What can be checked without you ────────────────────────────────────────────────────────────────────────────
# Each line: works | partial | no | untested, then a short note. "untested" means: you check it.

gpu="untested"
if have glxinfo; then
  r=$(glxinfo -B 2>/dev/null | sed -n 's/^OpenGL renderer string: //p')
  case $r in
    *llvmpipe*|*softpipe*) gpu="no | software rendering ($r)" ;;
    "") ;;
    *) gpu="works | $r" ;;
  esac
fi

audio="untested"
if have pactl; then
  sinks=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | grep -v -i -E 'auto_null|dummy')
  if [[ -n $sinks ]]; then audio="partial | outputs found: $(paste -sd, <<<"$sinks"); confirm you hear sound"
  else audio="no | no audio outputs"; fi
fi

battery="untested"
for b in /sys/class/power_supply/*; do
  [[ $(cat "$b/type" 2>/dev/null) == Battery && $(cat "$b/scope" 2>/dev/null) != Device ]] || continue
  cap=$(cat "$b/capacity" 2>/dev/null); st=$(cat "$b/status" 2>/dev/null)
  if [[ -n $cap ]]; then battery="works | $cap%, $st"; else battery="partial | found, no charge level"; fi
  break
done
[[ $battery == untested && -d /sys/class/power_supply ]] && battery="no | no battery found"

wifi="untested"
if have nmcli; then
  s=$(nmcli -t -f TYPE,STATE device 2>/dev/null | grep '^wifi:' | head -1 | cut -d: -f2)
  case $s in
    connected) wifi="works | connected" ;;
    "") wifi="no | no Wi-Fi device" ;;
    *) wifi="partial | device found ($s)" ;;
  esac
fi

bluetooth="untested"
if [[ -d /sys/class/bluetooth ]] && compgen -G '/sys/class/bluetooth/hci*' >/dev/null; then
  bluetooth="partial | controller found; confirm pairing a device"
elif [[ -d /sys/class/bluetooth ]]; then bluetooth="no | no controller"; fi

webcam="untested"
cams=$(for d in /sys/class/video4linux/*; do cat "$d/name" 2>/dev/null; done | sort -u | grep -v -i -E '^msm_|^ir:|venus|iris|camss|isp|decoder|encoder' | paste -sd, - | sed 's/,/, /g')
[[ -n $cams ]] && webcam="partial | video devices: $cams; confirm a picture"

npu="untested"
if compgen -G '/dev/fastrpc-cdsp*' >/dev/null; then npu="partial | /dev/fastrpc-cdsp present"; fi

nvme="untested"
if compgen -G '/sys/class/nvme/nvme*' >/dev/null; then
  errs=$(journalctl -k -b -o cat 2>/dev/null | grep -c -i -E '^nvme nvme[0-9]+: .*(timeout|reset)|AER: Uncorrect')
  if [[ ${errs:-0} -eq 0 ]]; then nvme="works | no timeouts, resets or uncorrected errors this boot"
  else nvme="partial | $errs timeout/reset/uncorrected messages this boot (journalctl -k -b)"; fi
fi

suspend="untested"
n=$(journalctl -b 2>/dev/null | grep -c 'PM: suspend exit')
[[ ${n:-0} -gt 0 ]] && suspend="partial | resumed $n time(s) this boot; say how reliable it is"

# ── The report ──────────────────────────────────────────────────────────────────────────────────────────────────
report=$(cat <<EOF
### Laptop
- Model: $model
- SoC: $soc
- Device tree: \`$board\`
- Firmware (BIOS): ${bios:-unknown}

### System
- OS: $os
- Kernel: $kernel
- Desktop: $desktop ($session)
- Packages: $install
- Report date: $(date +%F)

### Status (works / partial / no / untested)
| Feature | Status | Notes |
|---|---|---|
| Boot | works | this report ran on it |
| Display and graphics | ${gpu%% | *} | ${gpu#* | } |
| Sound | ${audio%% | *} | ${audio#* | } |
| Battery | ${battery%% | *} | ${battery#* | } |
| Wi-Fi | ${wifi%% | *} | ${wifi#* | } |
| Bluetooth | ${bluetooth%% | *} | ${bluetooth#* | } |
| Webcam | ${webcam%% | *} | ${webcam#* | } |
| NVMe stability | ${nvme%% | *} | ${nvme#* | } |
| Suspend and resume | ${suspend%% | *} | ${suspend#* | } |
| External display (USB-C/HDMI) | untested | |
| Keyboard backlight, Fn keys | untested | |
| NPU | ${npu%% | *} | ${npu#* | } |
EOF
)
# A status with no note leaves "untested | untested": drop the repeat.
report=$(sed 's/| untested | untested |/| untested | |/' <<<"$report")

echo "$report"

if [[ ${1:-} != --no-link ]]; then
  enc() { python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.stdin.read(), safe=""))'; }
  if have python3; then
    echo
    echo "Check the report above, then open this link to file it (nothing is sent until you press Create):"
    echo "https://github.com/$REPO/issues/new?template=hardware-report.yml&title=$(printf 'Hardware report: %s' "$model" | enc)&report=$(printf '%s' "$report" | enc)"
  else
    echo
    echo "Copy the report above into a new issue: https://github.com/$REPO/issues/new?template=hardware-report.yml"
  fi
fi
