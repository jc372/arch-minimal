# bootaarch

bootaarch is an independent installer for Snapdragon laptops that sets up a minimal system based on Arch Linux ARM (aarch64) with KDE Plasma.

Formerly arch-minimal; old links redirect here.

bootaarch releases the source and tools to build your own installer ISO. Redistribution rights for
some of the OEM firmware used in the image remain unverified, so the project is switching to local
builds. Keep your locally generated image for your own use.

## Instructions for building the ISO in Windows

Use **Windows 11 on Arm**, an internet connection, and WSL 2. The builder imports **Arch Linux ARM** into
WSL, so you do not need to install Ubuntu or find Arch Linux ARM in the Microsoft Store. If Windows is
running in a VM, its host must expose nested virtualization for WSL 2. The one-script Windows build, including the copy of the ISO to Windows, has run on Windows 11 on Arm.

### Install WSL 2

If WSL 2 is already installed, skip this step. Otherwise, open **PowerShell as Administrator** and run:

```powershell
wsl --install --no-distribution
```

Restart Windows if prompted. Open a regular PowerShell window for the remaining steps.

### Build with one script

```powershell
$download = Join-Path $HOME 'Downloads\bootaarch'
New-Item -ItemType Directory -Force -Path $download | Out-Null
Set-Location -LiteralPath $download

curl.exe --fail --location --output build-windows.ps1 https://raw.githubusercontent.com/thinhammer/bootaarch/main/build-windows.ps1
if ($LASTEXITCODE -ne 0) { throw 'Could not download build-windows.ps1.' }

powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\build-windows.ps1
```

| What | Where it goes |
| --- | --- |
| PowerShell script | `%USERPROFILE%\Downloads\bootaarch\build-windows.ps1` |
| Arch Linux ARM download and Linux build helper | `%LOCALAPPDATA%\bootaarch-build\` |
| WSL 2 distro and its virtual disk | `bootaarch-build`, stored under `%LOCALAPPDATA%\bootaarch-build\wsl\` |
| Source checkouts and build dependencies | Inside `bootaarch-build`. The source checkouts are in `/home/builder/`. |
| Finished ISO and SHA-256 checksum | `%USERPROFILE%\Downloads\bootaarch\` |

The script downloads the roughly 830 MB Arch Linux ARM filesystem from an Arch Linux ARM mirror and
verifies it before import. The build downloads the bootaarch and Jigs source from GitHub, then gets Linux
packages and firmware from Arch Linux ARM and Omarchy. It verifies the finished ISO in WSL, then copies it using
Windows-native file I/O and verifies SHA-256 again before publishing the ISO. If the transfer fails, the verified
source remains inside WSL. Add `-Channel rc` to the last PowerShell command to select Omarchy RC, or
`-OutputDirectory 'D:\ISOs'` to choose a different output folder.

The first build takes a while: it includes about 1 GB of laptop firmware, with each download shown. Compiling the
graphical installer and Jigs prints nothing for a few minutes, and so does checking and copying the finished ISO.

Run the same commands again to update an existing build. The script reuses the
`bootaarch-build` WSL distro, updates both source checkouts, and repacks the existing
live system with the current installer and boot image. Downloaded package and
firmware caches are kept; the Arch Linux ARM filesystem is downloaded and imported
only when the dedicated distro does not exist. A failed WSL listing stops the build.

For another VirtualBox test, keep the existing VM and attach the newly verified
ISO to its optical drive. Check the ISO before starting it:

```powershell
Get-FileHash .\bootaarch-20261216.iso -Algorithm SHA256
Get-Content .\bootaarch-20261216.iso.sha256
```

Use the filename from your build. The two hashes must match. If an install stops,
save `/tmp/bootaarch-install.log` before restarting: the live system's temporary log
is lost on shutdown. An ARM VM may have no DMI identity; the installer continues
with general settings in that case. Qualcomm firmware warnings concern Snapdragon
hardware and do not by themselves diagnose a VM install failure.

### Build manually

These steps use a separate WSL distro named `bootaarch-manual`. Choose this path if you want to run
the download, import and build yourself.

**1. Download, verify and import Arch Linux ARM.** Run in regular PowerShell:

```powershell
$state = Join-Path $env:LOCALAPPDATA 'bootaarch-manual'
$instance = Join-Path $state 'wsl'
$archive = Join-Path $state 'ArchLinuxARM-aarch64.tar.gz'
$tarPath = Join-Path $state 'ArchLinuxARM-aarch64.tar'
$expected = '42a4eeaa038994ffd31fa173256ef2f0ef511358eeb41b9ea1f8626391b9b319'
New-Item -ItemType Directory -Force -Path $instance | Out-Null

curl.exe --fail --location --output $archive https://ca.us.mirror.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
if ($LASTEXITCODE -ne 0) { throw 'The Arch Linux ARM download failed.' }
if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expected) {
    throw 'The Arch Linux ARM checksum does not match. Stop before importing.'
}

$source = [IO.File]::OpenRead($archive)
try {
    $gzip = [IO.Compression.GzipStream]::new($source, [IO.Compression.CompressionMode]::Decompress)
    try {
        $tar = [IO.File]::Create($tarPath)
        try { $gzip.CopyTo($tar) } finally { $tar.Dispose() }
    } finally { $gzip.Dispose() }
} finally { $source.Dispose() }

wsl --import bootaarch-manual $instance $tarPath --version 2
if ($LASTEXITCODE -ne 0) { throw 'The WSL import failed.' }
Remove-Item -LiteralPath $tarPath
wsl -d bootaarch-manual -u root --cd /
```

The archive and virtual disk stay under `%LOCALAPPDATA%\bootaarch-manual\`. For a later build, open
the existing distro with the last `wsl` command and skip the import.

**2. Install build tools and prepare the build user.** Run in the Arch Linux ARM root shell that opened:

```bash
set -e
pacman-key --init
pacman-key --populate archlinuxarm
pacman -Syu --needed base-devel git curl cmake qt6-base qt6-declarative \
  arch-install-scripts systemd-ukify dosfstools mtools libisoburn squashfs-tools openssh polkit python

keyring=$(mktemp)
commit=72dcd7725dfb1023b2e83511ba49f89a874d0415
curl -fsSL "https://raw.githubusercontent.com/omacom/omarchy-pkgs/$commit/pkgbuilds/omarchy-keyring/omarchy.gpg" -o "$keyring"
keys=$(gpg --batch --show-keys --with-colons "$keyring" |
  awk -F: '$1 == "pub" { primary = 1 } $1 == "fpr" && primary { print $10; primary = 0 }')
expected=$'40DFB630FF42BCFFB047046CF0134EE680CAC571\n0C370F6E842C95CE724A651F8421F6BC798B6132'
test "$keys" = "$expected"
pacman-key --add "$keyring"
while IFS= read -r fingerprint; do
  pacman-key --lsign-key "$fingerprint"
done <<<"$keys"
rm -- "$keyring"

id builder >/dev/null 2>&1 || useradd --create-home --shell /bin/bash builder
runuser -u builder -- unshare --map-auto --map-root-user --mount true
runuser -u builder -- /bin/bash
```

If the namespace check fails, stop and report its error. The ISO builder needs those Linux namespaces.

**3. Download the sources and build the ISO.** Run in the `builder` shell that opened:

```bash
cd "$HOME"
git clone https://github.com/thinhammer/bootaarch.git
git clone https://github.com/thinhammer/jigs.git
cd bootaarch
bash build-image.sh stable
```

For a later build, update the existing checkouts with `git -C ~/bootaarch pull --ff-only` and
`git -C ~/jigs pull --ff-only` before running the builder again. The ISO and checksum are written to
`/home/builder/bootaarch/build/` inside WSL.

**4. Copy and verify the result in Windows.** Open a separate regular PowerShell window:

```powershell
$build = '\\wsl.localhost\bootaarch-manual\home\builder\bootaarch\build'
$output = Join-Path $HOME 'Downloads\bootaarch'
New-Item -ItemType Directory -Force -Path $output | Out-Null

$iso = Get-ChildItem -LiteralPath $build -Filter 'bootaarch-*.iso' |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $iso) { throw 'No bootaarch ISO was found. Check the build output.' }
$checksum = $iso.FullName + '.sha256'
$expected = ((Get-Content -LiteralPath $checksum -Raw).Trim() -split '\s+')[0]
Copy-Item -LiteralPath $iso.FullName, $checksum -Destination $output -ErrorAction Stop
if ((Get-FileHash -LiteralPath (Join-Path $output $iso.Name) -Algorithm SHA256).Hash -ne $expected) {
    throw 'The ISO checksum does not match.'
}
Get-Item -LiteralPath (Join-Path $output $iso.Name)
```

### Write the USB installer

Download the Windows ARM64 version of [Rufus](https://rufus.ie/en/). Select the verified
`bootaarch-YYYYMMDD.iso` from `Downloads\bootaarch` and the USB stick you want to overwrite. If Rufus
offers a choice, select **DD Image mode**, which writes the image as it is. Then follow
[Install alongside Windows](#install-alongside-windows).

If the boot stops at a `#` prompt saying a `/dev/disk/by-label/BA_...` device did not show up, run `blkid`. If the
stick is listed with another label, write it again in DD Image mode. If it isn't listed, try another USB port, or turn
a USB-C plug over.

[Microsoft's WSL installation guide](https://learn.microsoft.com/windows/wsl/install) ·
[Importing a custom WSL distribution](https://learn.microsoft.com/windows/wsl/use-custom-distro)

## About bootaarch

It uses [Omarchy’s](https://github.com/basecamp/omarchy) Snapdragon kernel, device trees, firmware and
hardware support packages, while KDE Plasma, the base system and most applications come from the
Arch Linux ARM repositories, downloaded from Arch Linux ARM’s own mirrors. Only what Arch Linux ARM doesn’t package
comes from Omarchy’s servers. Omarchy’s tested snapshot of Arch Linux ARM remains an opt-in choice, for when a newer
package doesn’t work with its kernel.

The goal is to make it easy to install a largely vanilla Arch Linux ARM system while benefiting from
the excellent work the Omarchy team has done to bring Linux to Snapdragon laptops.

The base install includes Limine, NetworkManager, SDDM, Plasma, audio, Bluetooth, a terminal, a file manager
and Chromium. Optional applications are installed after first login.

## Install alongside Windows

> [!WARNING]
> **If you're unsure which partitions are safe to change or how to recover your machine, don't proceed.**
> Back up your data to another drive and verify that you can restore it. You install at your own risk.
> We take no responsibility for data loss, damage to your machine or a system that no longer boots.

Snapdragon laptops often have a surprising number of small partitions. Some contain firmware the
laptop needs to boot, including partitions named `NHLOS`, `UpdateCapsule` and `ToolsFv`. **Leave them
alone.** Don't delete, move, resize or format them, even if Windows shows no drive letter. Leave the
existing EFI, recovery and reserved partitions alone too.

### How I set up my A16

I upgraded my A16 to a 2 TB SSD. Alongside the factory system partitions, I kept Windows, set up a
separate partition for my Linux data, gave bootaarch its own 2 GiB EFI partition and a root partition for
the bootaarch installation, and left 50 GB unallocated to try other distros later.

You can skip the separate data partition and the 50 GB reserve. The default installer uses the
**largest contiguous block of unallocated space** on the selected disk. It takes 2 GiB for bootaarch's EFI
partition and uses the rest of that block for bootaarch. It won't automatically set aside space for another
distro or create a separate data partition.

### Make room in Windows

1. Press `Win + X` and open **Disk Management**. Find the Windows volume (usually `C:`) on the GPT disk
   where you want to install bootaarch.
2. Right-click the Windows volume and choose **Shrink Volume**. Enter the amount to free in MB.
   For example, enter `102400` to free 100 GiB. This is how much space Windows gives up.
3. Click **Shrink**. Check that the disk now shows at least **32 GiB** in one continuous block marked
   **Unallocated**. Leave that space unformatted. The installer creates the bootaarch partitions there.

If Windows won't shrink the volume enough, stop and review
[Microsoft's guide to shrinking a volume](https://learn.microsoft.com/en-us/windows-server/storage/disk-management/shrink-a-basic-volume)
before making any other changes.

### Prepare the installer ISO

Build and verify the image using the [Windows instructions](#instructions-for-building-the-iso-in-windows)
or the [AArch64 Linux instructions](#build-on-aarch64-linux). Write it to a USB stick before continuing.

### Boot the installer

1. If Windows uses BitLocker or Device Encryption, make sure you can access your recovery key from
   another device before changing firmware settings. Changing Secure Boot can trigger a
   [BitLocker recovery prompt](https://learn.microsoft.com/en-us/windows/security/operating-system-security/data-protection/bitlocker/recovery-process).
2. Restart into your laptop's UEFI settings, **disable Secure Boot** and save the change. This turns
   off boot signature checks. Boot the USB drive in UEFI mode, connect to the network and choose
   the option to install into unallocated space.
   Both the Qt Quick interface and the text installer run [install.sh](install.sh).
3. Review the partition plan. The default mode creates a dedicated 2 GiB EFI system partition and a root
   partition. It preserves existing partitions, including the Windows EFI partition.
   **If the installer asks you to type `DELETE`, stop and go back.** Installing into unallocated
   space never requires this. Choose the unallocated space you created in Windows.
4. **Windows may still start automatically after installation.** The installer adds a boot entry for bootaarch
   and keeps your current default boot option first. To start bootaarch, restart your laptop, open the
   one-time UEFI boot menu and select **Limine**.
5. Reconnect to Wi-Fi in KDE Plasma. The live environment’s network profile does not persist.

### What if I want to replace an existing installation?

- **Replace selected partitions** deletes everything on the partitions you choose. Check the list
  carefully, especially if you keep your Linux data on a separate partition.
- **Erase the whole disk** deletes everything on that drive, including Windows and recovery partitions.
  The installer only offers this option on eligible drives.

Both options require you to type `DELETE`. If the partitions you pick include a working installation (one with
its own EFI partition and a firmware boot entry), the installer also asks you to type `WORKING`. Read the [partition safeguards and recovery notes](docs/installation.md#your-disk-unallocated-space-unless-you-choose-otherwise)
before choosing either one.

## Jigs (formerly Apps & Helpers)

We use CachyOS and Bazzite and like how their app installers let us select software after setup.
We built [Jigs](https://github.com/thinhammer/jigs) to combine those workflows so we can
reinstall bootaarch quickly and restore our usual tools without adding them all to the base image.

The ISO bundles `jigs`. It opens automatically on first login and displays the commands for each
selection before execution. Options include browsers, editors, Tailscale, Sunshine and Steam.

On the Zenbook A16 it also offers **Hexagon NPU (Zenbook A16)**, shown only on that laptop. It sets up the NPU for
programs such as llama.cpp's Hexagon backend: [omarchy]'s `fastrpc` and the A16 firmware with the NPU's DSP shells,
access to the NPU for your account, and a kernel driver fix built here,
[`packages/fastrpc-reclaim-dkms`](packages/fastrpc-reclaim-dkms/README.md). Without the fix, every NPU program that is
interrupted (Ctrl-C, a timeout) leaks its NPU mappings until the next reboot, and after a few of those new programs
can't start on the NPU.

## Package sources and updates

System updates come from the Arch Linux ARM repositories and Omarchy. For an unqualified package name,
pacman selects the first repository containing that name, even if a later repository has a newer version.
The installed [pacman.conf](pacman.conf) defines this priority.

```text
Highest priority
    [core]      Arch Linux ARM    Base system, pacman, systemd
       ↓
    [extra]     Arch Linux ARM    Plasma, browsers, desktop applications
       ↓
    [alarm]     Arch Linux ARM    ARM-specific packages
       ↓
    [omarchy]   Omarchy           linux-omarchy, device trees, firmware, boot tools
Lowest priority
```

The default configuration pairs Omarchy’s `stable` channel with its tested snapshot of the three Arch Linux
ARM repositories. The installer also offers `rc` and direct Arch Linux ARM mirrors. Direct mirrors may
provide newer packages than those tested with the selected kernel. Neither choice changes repository priority.

**Snapdragon X2 audio exception.** The installer explicitly requests `omarchy/alsa-ucm-conf` for X2 sound
profiles. A local-version-newer warning is expected until Arch Linux ARM publishes a newer build.

Run `sudo pacman -Syu` or select **Update everything** in Jigs. A full upgrade includes kernel
and firmware packages. Avoid partial upgrades such as running `pacman -Sy` followed by a single package install.

## Hardware validation

| Model | SoC | Verified |
|---|---|---|
| ASUS Zenbook A16 (UX3607OA) | Snapdragon X2 Elite | 2026-12-13: graphical install alongside Windows, partition replacement, boot and Plasma login. 2026-12-16: USB boot and install from an ISO built on Windows |
| ASUS Vivobook S15 (S5507QA) | Snapdragon X Plus (X1P-42-100) | 2026-12-13: ISO install, boot, audio and battery reporting |

Other models with a device tree in `linux-omarchy` use the generic configuration unless a
[model profile](models/) exists. They remain unverified here.

The [compatibility list](docs/hardware.md) has the details for each laptop, feature by feature. If you run Linux on a
Snapdragon laptop, with bootaarch or any other distribution, please add yours: `bash tools/hardware-report.sh`
gathers the details (it only reads your system and leaves out serial numbers, addresses and names) and prints a link
to a [hardware report](https://github.com/thinhammer/bootaarch/issues/new?template=hardware-report.yml) with them filled in.

## Known issues

- **Suspend and resume** can fail intermittently. Save work before suspending and shut down overnight.
- **USB, Wi-Fi and system freezes** may require a restart. If a USB-C installer fails to enumerate on an X1
  or SC8280XP system, reverse the connector or try USB-A.
- **Zenbook A16 NVMe** can freeze at PCIe Gen4. The ISO and installed device tree limit the SSD link to Gen3.
  Occasional `severity=Correctable` messages indicate link recovery. Check `journalctl -k -b` for repeated
  timeouts, uncorrected errors, NVMe resets or I/O failures. Back up data and report persistent errors.
- **Vivobook S15 audio and battery reporting** may be affected if the installer cannot download or verify
  the ASUS ADSP firmware override. Installation continues after a warning.

## Reporting defects

Please [send defects and installation issues to me here](https://github.com/thinhammer/bootaarch/issues/new).
Include the laptop model and SoC, ISO date, repository channel and mirror choice, steps to reproduce,
and expected and observed behavior. For installer failures, copy `/tmp/bootaarch-install.log` from the
live system before rebooting. For runtime failures, include `uname -r` and relevant kernel log entries.
Remove personal information and credentials before posting.

## Build on AArch64 Linux

Run the build as a regular user on Arch Linux ARM with working user namespaces and an internet
connection. The builder uses Arch's `pacstrap`, `arch-chroot` and `makepkg`.

```sh
sudo pacman -Syu --needed base-devel git cmake qt6-base qt6-declarative arch-install-scripts \
  systemd-ukify dosfstools mtools libisoburn squashfs-tools curl openssh polkit python
git clone https://github.com/thinhammer/bootaarch.git
git clone https://github.com/thinhammer/jigs.git
cd bootaarch
bash build-image.sh stable
```

The build writes an ISO and its SHA-256 checksum to `build/`. Use `rc` in place of `stable` if you
want to build with Omarchy's release candidate channel.

See the [technical reference](docs/installation.md) for disk handling, text-mode dry runs, ISO boot
flow, Snapdragon firmware overrides and QEMU/KVM tests.

## Acknowledgments

Thank you to the Omarchy developers for their work on Snapdragon support. We use Omarchy’s early
USB-C initialization code, and our disk allocation logic follows
[Omarchy’s ISO installer](https://github.com/omacom/omarchy-iso).

Thanks also to the Arch Linux and Arch Linux ARM maintainers, Linux and Qualcomm platform contributors,
the KDE and Limine teams, Jens Glathe and the Vivobook audio contributors, and the CachyOS and Bazzite
teams for their installer designs. We appreciate everyone who maintains packages, tests hardware,
documents workarounds and reports defects.

## Trademarks

bootaarch is an independent project. It is not affiliated with, sponsored or endorsed by Arch Linux, Arch Linux ARM,
Omarchy, Basecamp, KDE or any laptop maker. Their names appear here only to say where software comes from or what it
works with, and belong to their owners. The installed system is based on Arch Linux ARM; it is not Arch Linux or
Arch Linux ARM as their projects distribute them.

## License

MIT (`LICENSE`). Files from other projects keep their own licenses: Omarchy's Snapdragon early startup
(`files/qcom/`, MIT, see `files/qcom/LICENSE`) and the Vivobook S15 audio overlay (`files/vivobook-s15-audio/`,
BSD 3-Clause, see its `LICENSE`), and the FastRPC driver fix (`packages/fastrpc-reclaim-dkms/`, GPL-2.0-only, like the
kernel file it changes).
