# arch-minimal

arch-minimal installs Arch Linux ARM (aarch64) with KDE Plasma on Snapdragon laptops. It is built primarily
on [Omarchy](https://github.com/basecamp/omarchy). We use Omarchy’s Snapdragon kernel, device trees,
firmware packages and early USB-C initialization. The disk allocation logic follows
[Omarchy’s ISO installer](https://github.com/omacom/omarchy-iso).

The base install includes Limine, NetworkManager, SDDM, Plasma, audio, Bluetooth, a terminal, a file manager
and Chromium. Optional applications are installed after first login.

## Install alongside Windows

[Download the latest ISO](https://sourceforge.net/projects/arch-minimal-snapdragon/files/latest/download)
or select a [dated release and its SHA-256 checksum](https://sourceforge.net/projects/arch-minimal-snapdragon/files/).
For the 2026-12-13 release, download the
[ISO](https://sourceforge.net/projects/arch-minimal-snapdragon/files/12-13-2026/arch-minimal-20261213.iso/download)
and [checksum](https://sourceforge.net/projects/arch-minimal-snapdragon/files/12-13-2026/arch-minimal-20261213.iso.sha256/download)
into the same directory and verify the image before writing it to USB.

```sh
sha256sum -c arch-minimal-20261213.iso.sha256
# Expected SHA-256: 772af509afee5ee6efebc31f968f9f7a795192565327f54ac6f062f7f51baf57
```

1. Back up your data. In Windows Disk Management, shrink the Windows volume to leave at least **32 GiB of
   contiguous unallocated space** on a GPT disk.
2. Boot the USB drive in UEFI mode. Connect to the network and select the unallocated space in the installer.
   Both the Qt Quick interface and the text installer run [install.sh](install.sh).
3. Review the partition plan. The default mode creates a dedicated 2 GiB EFI system partition and a root
   partition. It preserves existing partitions, including the Windows EFI partition.
4. Select **Limine** in the firmware boot menu. The installer appends its boot entry to the existing boot order.
5. Reconnect to Wi-Fi from Plasma or run `nmtui`. The live environment’s network profile does not persist.

**Reinstalling can delete data.** Partition replacement deletes the selected partitions. Whole-disk erase
also removes Windows and recovery data on eligible disks. Both modes require typing `DELETE`.
Review the [partition safeguards and recovery notes](docs/installation.md#your-disk-unallocated-space-unless-you-choose-otherwise)
before using either mode.

## Apps & Helpers

We use CachyOS and Bazzite and like how their app installers let us select software after setup.
We built [Apps & Helpers](https://github.com/jc372/arch-apps) to combine those workflows so we can
reinstall Arch quickly and restore our usual tools without adding them all to the base image.

The ISO bundles `arch-apps`. It opens automatically on first login and displays the commands for each
selection before execution. Options include browsers, editors, Tailscale, Sunshine and Steam.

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

Run `sudo pacman -Syu` or select **Update everything** in Apps & Helpers. A full upgrade includes kernel
and firmware packages. Avoid partial upgrades such as running `pacman -Sy` followed by a single package install.

## Hardware validation

| Model | SoC | Verified on 2026-12-13 |
|---|---|---|
| ASUS Zenbook A16 (UX3607OA) | Snapdragon X2 Elite | Graphical install alongside Windows, partition replacement, boot and Plasma login |
| ASUS Vivobook S15 (S5507QA) | Snapdragon X1 Plus (X1P-42-100) | ISO install, boot, audio and battery reporting |

Other models with a device tree in `linux-omarchy` use the generic configuration unless a
[model profile](models/) exists. They remain unverified here.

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

Please [send defects and installation issues to me here](https://github.com/jc372/arch-minimal/issues/new).
Include the laptop model and SoC, ISO date, repository channel and mirror choice, steps to reproduce,
and expected and observed behavior. For installer failures, copy `/tmp/arch-minimal-install.log` from the
live system before rebooting. For runtime failures, include `uname -r` and relevant kernel log entries.
Remove personal information and credentials before posting.

## Build and test

Run `bash build-image.sh stable` or `bash build-image.sh rc` as a regular user. The build expects an
[arch-apps](https://github.com/jc372/arch-apps) checkout alongside this repository and writes
`build/arch-minimal-<date>.iso`.

See the [technical reference](docs/installation.md) for disk handling, text-mode dry runs, ISO boot flow,
Snapdragon firmware overrides and QEMU/KVM tests.

## Acknowledgments

Thank you to the Omarchy developers for the Snapdragon enablement and installer work this project builds on.
Thanks also to the Arch Linux and Arch Linux ARM maintainers, Linux and Qualcomm platform contributors,
the KDE and Limine teams, Jens Glathe and the Vivobook audio contributors, and the CachyOS and Bazzite
teams for their installer designs. We appreciate everyone who maintains packages, tests hardware,
documents workarounds and reports defects.

## License

MIT (`LICENSE`). Files from other projects keep their own licenses: Omarchy's Snapdragon early startup
(`files/qcom/`, MIT, see `files/qcom/LICENSE`) and the Vivobook S15 audio overlay (`files/vivobook-s15-audio/`,
BSD 3-Clause, see its `LICENSE`).
