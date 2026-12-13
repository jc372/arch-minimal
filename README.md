# arch-minimal

A plain-text installer for a minimal Arch Linux ARM on Snapdragon laptops, next to Windows. One script, `install.sh`,
that you can read top to bottom: it says what it is about to do, prints every command before running it, and keeps a
log.

You get the base system, the laptop's kernel, device trees and firmware, the Limine bootloader, NetworkManager, sudo,
one user, and a lean KDE Plasma desktop (the set the Zenbook A16 runs: Plasma, its login screen, sound, Bluetooth,
a terminal, a file manager and Chromium). Apps come afterwards, from the desktop.

## After installing: three things to know

1. **Join your network again after the first restart.** Nothing carries over from the live system: the Wi-Fi network
   you joined to install is not saved in the new system. Click the network icon in the panel (or run `nmtui`) and
   connect.
2. **If USB, Wi-Fi or the system misbehaves, restart.** Snapdragon support in Linux is still young: now and then
   USB or Wi-Fi stops working, or the laptop freezes, and a restart clears it. Sleep is the one known problem that
   comes back ([below](#known-issue-sleep)). Fixes arrive as firmware and kernel updates from Omarchy's packages,
   so keep up with Omarchy's update announcements and install updates regularly: `sudo pacman -Syu`, or "Update
   everything" in Apps & Helpers. Coming soon: [Shrew](https://github.com/jc372/shrew), the system monitor in Apps &
   Helpers, will tell you when firmware or kernel updates have arrived since your last kernel update.
3. **"Correctable PCIe errors" are not a failing drive.** The kernel log (and Shrew's Kernel page) can show a few
   lines such as `nvme 0005:01:00.0: PCIe Bus Error: severity=Correctable` followed by `[12] Timeout | Transmitter |
   Data Link Layer`. The link to the SSD had a glitch and the hardware sent the data again by itself: nothing was
   lost, and a handful per boot is normal on these laptops for now. Shrew shows them in grey, for information. Worry
   only if they climb into the hundreds in one boot (Shrew turns them yellow), if they come with freezes, or if the log
   says **Uncorrected** or **Fatal**, or shows `I/O error` or the SSD resetting (Shrew turns those red): then save
   your work, restart, and install updates.

## Your disk: unallocated space, unless you choose otherwise

- Normally it **never changes, moves, resizes or formats an existing partition**. That includes Windows, its EFI
  partition, recovery, and any other system. (The two choices below that delete something are only made by you.)
- It adds two partitions in **unallocated space** on a **GPT** disk: its own 2 GiB EFI partition and the system.
  It needs at least 32 GiB in one piece. Make room in Windows first: shrink its partition in Disk Management.
- If no disk has that much, **it stops before changing anything**. It also refuses MBR disks, disks with anything
  mounted, and the USB stick it started from.
- It saves the partition table before changing it. Afterwards it checks that every existing entry is unchanged,
  character for character. If any step after that fails, it removes only the two partitions it added.
- A **completely blank** disk (no partition table, nothing on it at all), such as a virtual machine's new disk or a
  new second drive, gets an empty GPT table first, after you confirm. A laptop's own disk is never blank. On
  Snapdragon it also holds the firmware's own partitions (`NHLOS`, `UpdateCapsule`, `ToolsFv` and others, next to
  Windows'): if it was wiped, restore the maker's recovery image first.
- **Only if you choose it, and type DELETE**, it can instead:
  - **install over partitions you pick**: every partition on the disk is listed, and you tick the ones to delete,
    side by side, such as a previous install's `ARCH_EFI` and `ARCH_ROOT` (a failed install's too), or another
    distribution's (Ubuntu's). Only Linux partitions (a Linux type, encrypted ones included, or an ext4, btrfs, xfs or
    f2fs file system) and EFI partitions Windows doesn't start from can be ticked; never Windows' partitions, the
    laptop's firmware partitions or anything in use, and the list says why for each. The install gets their space
    with the unallocated space next to them (32 GiB at least). It deletes only those partitions, removes the
    firmware's boot entries that start from a deleted EFI partition, and those of a system it finds on them
    (`\EFI\<its id>\`, from its `os-release`, for ext4), checks that every other partition is unchanged, and
    installs there;
  - **erase a whole disk**, Windows and its recovery included (you also type the disk's name), but never one
    holding a Snapdragon laptop's firmware partitions (`NHLOS`, `ToolsFv`...) or any other partition that isn't
    Linux's, EFI's or Windows': the laptop may not work without them, and only its maker's recovery puts them back.
    The installer says which partitions stop it.
  Each shows a warning saying exactly what is deleted, and asks once more before writing.
- Windows' EFI partition isn't touched. Arch gets its own, and its firmware boot entry goes last, so whatever
  started first before still does. Pick "Limine" in the firmware's boot menu.

These rules follow Omarchy's free-space install (`omacom/omarchy-iso`, `free_space.py`). The one difference is that
arch-minimal never puts a boot loader on Windows' EFI partition, which Omarchy may do.

## The ISO

**Download the latest:** [arch-minimal ISO](https://sourceforge.net/projects/arch-minimal-snapdragon/files/latest/download)
from [SourceForge](https://sourceforge.net/projects/arch-minimal-snapdragon/files/), where each release has a folder
of its own, named for its date. The latest, 2026-12-13:
[arch-minimal-20261213.iso](https://sourceforge.net/projects/arch-minimal-snapdragon/files/12-13-2026/arch-minimal-20261213.iso/download)
(3.6 GB) and its [checksum](https://sourceforge.net/projects/arch-minimal-snapdragon/files/12-13-2026/arch-minimal-20261213.iso.sha256/download).
This build passed on the Zenbook A16 and Vivobook S15 (below). Check it before writing it to a stick:

    sha256sum -c arch-minimal-20261213.iso.sha256
    # arch-minimal-20261213.iso: OK
    # 772af509afee5ee6efebc31f968f9f7a795192565327f54ac6f062f7f51baf57

Or build it yourself:

    bash build-image.sh [stable|rc]     # builds build/arch-minimal-<date>.iso, as a normal user

One ISO for both uses, like Arch's own. In a virtual machine, start it from the CD drive (Virtual Machine Manager:
"Local install media"). For a laptop, write it to a USB stick with any image writer (dd, GNOME Disks, balenaEtcher).

The build needs no root and no containers. Packages go into a folder through pacstrap's unshare mode, which becomes
the live system: a squashfs with this repo in `/root/arch-minimal`, found at boot by Arch's archiso initramfs hook,
its changes kept in memory. The boot image carries a device tree for each Snapdragon laptop `linux-omarchy`
supports, and systemd-stub picks the one matching the laptop's firmware IDs. It sits in an EFI partition appended to
the ISO, which a CD drive starts through El Torito and a stick through its partition table.

Started from it, the screen shows the graphical installer: a few pages (network, disk, your account, a summary),
then the install, showing every command it runs and its output. It works with the trackpad or mouse and with the
keyboard alone (Tab between fields, Enter goes on, Esc goes back). After 5 minutes without input the screen goes
black, for OLED panels. The window is `gui/` (Qt Quick, drawn straight to the display, no desktop needed), and it runs
the same `install.sh`, giving it the answers in `ANSWER_*` variables and the two passwords through a pipe, never in
the environment, a file or the log. The disk rules below are the script's, so both ways install the same system.

"Text installer" on its first page, or the serial console, gives the text version, where root is logged in and sees
how to start it:

    bash /root/arch-minimal/install.sh             # the install, asking before each step
    DRY_RUN=1 bash /root/arch-minimal/install.sh   # every question and command, nothing changed

### USB-C on Snapdragon: Omarchy's early startup

The stick's initramfs carries Omarchy's Snapdragon early startup (`files/qcom/`, MIT, from `omacom/omarchy-iso`). It
starts the processor that reports USB-C plug orientation before looking for the stick, using Omarchy's modules
and boot options:

- **X2 laptops (Glymur, such as the Zenbook A16):** it attaches to the processor the firmware already runs. No
  files are needed, so this works on every X2 laptop.
- **X1 and SC8280XP laptops:** it starts their audio DSP when the files it needs are in linux-firmware. Today that
  covers the ThinkPad X13s and T14s Gen 6, XPS 13 9345, Yoga Slim 7x and Qualcomm's reference boards. Other laptops
  keep Omarchy's legacy path. A USB-C stick there may run at USB 2, or only in one plug orientation. Use a USB-A
  port where there is one.
- **Anything else** (a VM included): the hook does nothing.

`files/qcom/README.md` says what differs from Omarchy's copies. Omarchy's README for these files explains the
details, including how to report a slow stick.

The stick also carries the Zenbook A16's device tree with its SSD capped at PCIe Gen3, as the installed system
does. The SSD freezes at Gen4, and the installer writes to it.

## Where everything comes from

| Piece | From |
|---|---|
| Kernel `linux-omarchy`, device trees, `systemd-stub-omarchy` | Omarchy's package repo, `[omarchy]` |
| Snapdragon firmware (`linux-firmware-qcom`, Wi-Fi board data) and laptop support packages | `[omarchy]` |
| Limine and `limine-mkinitcpio-hook` | Their upstream projects, built by Omarchy |
| Everything else: `base`, systemd, pacman, NetworkManager, ... | Arch Linux ARM: `[core]`, `[extra]`, `[alarm]` |
| Initramfs modules and kernel options for a tested laptop | `models/<laptop>/`, copied from a working install |

You choose two sources during the install, and the script shows when each was last updated:

- **Omarchy channel:** `stable` (default) or `rc` (release candidates).
- **Arch Linux ARM from:** Omarchy's snapshot of it for that channel (default: the combination Omarchy tested), or
  Arch Linux ARM's own mirrors (newer, but not tested with Omarchy's kernel).

### Which build wins, and update order

pacman searches repos in the order `pacman.conf` lists them and takes a package from the first one that has it.
Arch Linux ARM's public repos come first, so whenever both publish a package (Chromium, Firefox, expat...), you get
Arch Linux ARM's build. `[omarchy]` is last and supplies what only Omarchy packages: the Snapdragon kernel
(`linux-omarchy`), laptop firmware and audio packages, `systemd-stub-omarchy`, Limine's tools, and apps such as
Sunshine and Steam for ARM. Step 6 of the install lists every package that comes from it.

One exception: on Snapdragon X2 laptops the install asks for `omarchy/alsa-ucm-conf` by name. It's upstream's newer
code, with the X2 sound profiles (Zenbook A16 and A14, Yoga Slim 7x) that Arch Linux ARM's release doesn't have yet.
Updates then keep the newer of the two: `pacman -Syu` takes Arch Linux ARM's once its version passes Omarchy's (until
then it says the local copy is newer, which is expected).

`sudo pacman -Syu` updates everything together. There's no separate kernel or firmware update. Partial updates
(`pacman -Sy` then installing one package) aren't supported on Arch.

## Laptops

Any Snapdragon laptop `linux-omarchy` has a device tree for boots with Omarchy's general setup. A laptop with a
`models/` folder also gets the initramfs modules and kernel options from a working install.

Tested and passed on two machines (any other Snapdragon laptop Omarchy supports should work, but is untested):

| Laptop | Chip | Settings | Tested |
|---|---|---|---|
| ASUS Zenbook A16 (UX3607OA) | Snapdragon X2 Elite | `models/asus-zenbook-a16` (with the SSD Gen3 cap) | **Passed** 2026-12-13: graphical install from the ISO next to Windows and a working install, over picked partitions and into unallocated space; boots and runs the desktop |
| ASUS Vivobook S15 (S5507QA) | Snapdragon X1 Plus (X1P-42-100) | General setup, plus the S15's ADSP firmware from ASUS and audio overlay (below) | **Passed** 2026-12-13: install from the ISO, boots, sound and battery reporting |

### Known issue: sleep

Sleep (suspend) still doesn't always work: in some cases the laptop doesn't sleep or doesn't wake properly. It can
work for days in a row before it suddenly happens. Until that's found, restart once a day and shut down at night
instead of sleeping.

### What every Snapdragon laptop gets

These come from Omarchy's own setup (`install/hardware/qualcomm/`, MIT); the files are in `files/snapdragon`, and
the installer shows each one before writing it.

- **Firmware packages, read from the device tree.** The live system's device tree names the signed firmware each
  DSP loads. What linux-firmware lacks is looked up in [omarchy], whose laptop packages each provide
  `qcom-firmware-<folder>` (the A16's is `asus-zenbook-a16-firmware`), with the same laptop's `-audio`, `-support`
  and `-sensors` packages. If no package has the audio DSP's firmware, its driver
  is turned off, as Omarchy does.
- **Vivobook S15 with Snapdragon X1P-42-100.** If the installed package contains the ADSP firmware pair known to
  fail on this laptop, the installer downloads the 369 MiB [ASUS board support package](https://www.asus.com/supportonly/s5507qa/helpdesk_download/).
  It verifies the archive and both replacement files before installing the pair as Linux firmware overrides.
  The installer works with BitLocker enabled and on systems without Windows. If the download or verification fails,
  installation continues with a message. The live ISO and installed boot image both use the Vivobook S15 audio
  overlay. The installed system reapplies it when the device-tree package updates and uses any sound
  configuration already supplied by that package. Built-in sound and battery reporting were tested on the
  S5507QA with the X1P-42-100 and Omarchy kernel 7.3.6-47. The overlay adapts the board audio configuration
  maintained by Jens Glathe and contributors in [jglathe/linux_ms_dev_kit](https://github.com/jglathe/linux_ms_dev_kit/blob/29191d265b4969446f39216e046b0c68a8cf04aa/arch/arm64/boot/dts/qcom/x1-asus-vivobook-s15.dtsi).
- `vulkan-freedreno` (Vulkan on the Adreno GPU).
- Initramfs modules for the platform, and the X1's or X2's display drivers and GPU microcode, so the disk-unlock
  screen shows on the built-in panel.
- Kernel options: `clk_ignore_unused pd_ignore_unused arm64.nopauth systemd.tpm2_wait=0 iommu.passthrough=0`.
- No shutdown watchdog (Snapdragon's can't count that long, so every shutdown printed an error).
- Chromium draws with OpenGL ES, decodes video on the Snapdragon video chip and finds the cameras through PipeWire
  (`/etc/skel/.config/chromium-flags.conf`).

Every encrypted install powers off after 5 minutes at the disk passphrase prompt if nobody types it
(`files/luks-idle-poweroff`, both the systemd and the busybox initramfs). After a crash a laptop restarts on its own and
would otherwise show the static prompt for hours, which burns into an OLED panel.

Every install also gets compressed swap in memory (`zram-generator`, Omarchy's sizing). Not carried over from
Omarchy: hibernation (X1 only, and involved), the NPU's device rule and the power-profile floor.

## After the first login: Apps & Helpers

The stick carries the [arch-apps](https://github.com/jc372/arch-apps) package (`tools/build-arch-apps.sh` builds it
from a checkout next to this one), and the installer adds it to the new system. At the first login it opens once,
to add apps (Steam, Sunshine, Tailscale, editors, browsers...), the way other distributions' welcome apps do. Each
item shows the exact commands before they run.

## Tests

Everything runs as a normal user (QEMU with KVM):

    bash test/make-test-disks.sh      # a 64 GiB disk laid out like Windows with 41 GiB free, and a full 16 GiB disk
    python3 test/vm-test.py refuse    # only the full disk: the installer must stop, and the disk must be unchanged
    python3 test/vm-test.py install   # install into the free space, boot it, unlock it, log in; Windows unchanged
    python3 test/vm-test.py blank     # as in Virtual Machine Manager: the ISO as a CD, a blank disk; install, log in
    python3 test/vm-test.py replace   # then reinstall over that install (DELETE); install, unlock, log in
    python3 test/vm-test.py erase     # then erase that disk (DELETE and its name); install, unlock, log in
    python3 test/vm-test.py gui       # the same through the graphical installer: keys and clicks, screenshots
    bash test/update-image.sh         # a new ISO with this checkout's installer, reusing the downloaded live system

`test/verify-disk.sh` records a checksum of every partition before a test and checks them after. The VM's serial
console goes to `build/test/<test>.log`.

## License

MIT (`LICENSE`). Files from other projects keep their own licenses: Omarchy's Snapdragon early startup
(`files/qcom/`, MIT, see `files/qcom/LICENSE`) and the Vivobook S15 audio overlay (`files/vivobook-s15-audio/`,
BSD 3-Clause, see its `LICENSE`).
