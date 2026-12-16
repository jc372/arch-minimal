# bootaarch

a minimal Arch Linux ARM (aarch64) installer for Snapdragon laptops, with KDE Plasma

Formerly arch-minimal; old links redirect here.

bootaarch releases the source and tools to build your own installer ISO. Redistribution rights for
some of the OEM firmware used in the image remain unverified, so the project is switching to local
builds. [Build the ISO](#build-the-iso) before following the installation steps.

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

Follow [Build the ISO](#build-the-iso) to create and verify your image. Use that ISO in the next step.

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

| Model | SoC | Verified on 2026-12-13 |
|---|---|---|
| ASUS Zenbook A16 (UX3607OA) | Snapdragon X2 Elite | Graphical install alongside Windows, partition replacement, boot and Plasma login |
| ASUS Vivobook S15 (S5507QA) | Snapdragon X Plus (X1P-42-100) | ISO install, boot, audio and battery reporting |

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

## Build the ISO

bootaarch publishes source and build tools because redistribution rights for some of the OEM firmware
in the ISO remain unverified. Your build downloads packages directly from Arch Linux ARM and Omarchy.
Keep the generated image for your own use.

### Windows 11 on Arm

Install WSL 2 if needed. Run the installation command in an administrator PowerShell and restart if
Windows prompts you:

```powershell
wsl --install --no-distribution
```

In a regular PowerShell window, download and run the builder:

```powershell
curl.exe -fL -o build-windows.ps1 https://raw.githubusercontent.com/thinhammer/bootaarch/main/build-windows.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\build-windows.ps1
```

The script downloads the Arch Linux ARM filesystem, checks its SHA-256, and imports it as a dedicated
WSL 2 instance named `bootaarch-build`. It builds in the Linux filesystem and copies the verified ISO
and checksum to `Downloads\bootaarch`. Use `-Channel rc` to select Omarchy RC. Windows on x64 requires
a separate AArch64 build environment. When Windows itself runs in a VM, the host must expose nested
virtualization for WSL 2. The end-to-end Windows build is pending its first hardware test.

[Microsoft's WSL installation guide](https://learn.microsoft.com/windows/wsl/install) ·
[Importing a custom WSL distribution](https://learn.microsoft.com/windows/wsl/use-custom-distro)

### AArch64 Linux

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
