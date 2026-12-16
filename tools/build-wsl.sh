#!/bin/bash
# Prepare the dedicated Arch Linux ARM WSL instance and run the normal ISO builder.
set -euo pipefail

channel=${1:?Pass stable or rc}
output=${2:?Pass the mounted Windows output directory}
case $channel in stable|rc) ;; *) echo "Use stable or rc." >&2; exit 2 ;; esac
[[ $(uname -m) == aarch64 && $EUID == 0 && -d $output ]] || {
  echo "Run this as root in the dedicated AArch64 WSL distro with a mounted output directory." >&2
  exit 1
}

pacman-key --init
pacman-key --populate archlinuxarm
pacman -Syu --needed --noconfirm base-devel git curl cmake qt6-base qt6-declarative \
  arch-install-scripts systemd-ukify dosfstools mtools libisoburn squashfs-tools openssh polkit python

# Trust the public Omarchy signing keys pinned to the reviewed keyring revision.
keyring=$(mktemp)
trap 'rm -f "$keyring"' EXIT
commit=72dcd7725dfb1023b2e83511ba49f89a874d0415
curl -fsSL "https://raw.githubusercontent.com/omacom/omarchy-pkgs/$commit/pkgbuilds/omarchy-keyring/omarchy.gpg" -o "$keyring"
keys=$(gpg --batch --show-keys --with-colons "$keyring" |
  awk -F: '$1 == "pub" { primary = 1 } $1 == "fpr" && primary { print $10; primary = 0 }')
expected=$'40DFB630FF42BCFFB047046CF0134EE680CAC571\n0C370F6E842C95CE724A651F8421F6BC798B6132'
[[ $keys == "$expected" ]] || { echo "Unexpected Omarchy keyring fingerprints." >&2; exit 1; }
pacman-key --add "$keyring"
while IFS= read -r fingerprint; do
  pacman-key --lsign-key "$fingerprint"
done <<<"$keys"

id builder >/dev/null 2>&1 || useradd --create-home --shell /bin/bash builder
if ! runuser -u builder -- unshare --map-auto --map-root-user --mount true; then
  echo "WSL could not create the user and mount namespaces required by pacstrap." >&2
  exit 1
fi

image="bootaarch-$(date +%Y%m%d).iso"
runuser -u builder -- /bin/bash -se -- "$channel" <<'BUILD'
set -euo pipefail
channel=$1
cd "$HOME"
for project in bootaarch jigs; do
  if [[ -d $project/.git ]]; then
    git -C "$project" pull --ff-only origin main
  else
    git clone --branch main "https://github.com/thinhammer/$project.git"
  fi
done
cd bootaarch
bash build-image.sh "$channel"
BUILD

builder_home=$(getent passwd builder | cut -d: -f6)
build=$builder_home/bootaarch/build
(cd "$build" && sha256sum -c "$image.sha256")
cp -- "$build/$image" "$build/$image.sha256" "$output/"
(cd "$output" && sha256sum -c "$image.sha256")
