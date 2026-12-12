# arch-minimal

A plain-text installer for a minimal Arch Linux ARM on Snapdragon laptops, next to Windows. One script, `install.sh`,
that you can read top to bottom: it says what it is about to do, prints every command before running it, and keeps a
log.

You get the base system, the laptop's kernel, device trees and firmware, the Limine bootloader, NetworkManager, sudo,
one user, and a lean KDE Plasma desktop (the set the Zenbook A16 runs: Plasma, its login screen, sound, Bluetooth,
a terminal, a file manager and Chromium). Apps come afterwards, from the desktop.

## Your disk: unallocated space only

- It **never changes, moves, resizes or formats an existing partition**. That includes Windows, its EFI partition,
  recovery, and any other system.
- It adds two partitions in **unallocated space** on a **GPT** disk: its own 2 GiB EFI partition and the system.
  It needs at least 32 GiB in one piece. Make room in Windows first: shrink its partition in Disk Management.
- If no disk has that much, **it stops before changing anything**. It also refuses MBR disks, disks with anything
  mounted, and the USB stick it started from.
- It saves the partition table before changing it. Afterwards it checks that every existing entry is unchanged,
  character for character. If any step after that fails, it removes only the two partitions it added.
- Windows' EFI partition isn't touched. Arch gets its own, and its firmware boot entry goes last, so whatever
  started first before still does. Pick "Arch Linux" in the firmware's boot menu.

These rules follow Omarchy's free-space install (`omacom/omarchy-iso`, `free_space.py`). The one difference is that
arch-minimal never puts a boot loader on Windows' EFI partition, which Omarchy may do.

## The USB image

    bash build-image.sh [stable|rc]     # builds build/arch-minimal-<date>.img, as a normal user

The build needs no root and no containers. Packages go into a folder through pacstrap's unshare mode. The image is
put together from plain files: a FAT partition with one boot image, and an ext4 live system with this repo in
`/root/arch-minimal`. The boot image carries a device tree for each Snapdragon laptop `linux-omarchy` supports, and
systemd-stub picks the one matching the laptop's firmware IDs. Write the image to a stick with any image writer.

On the stick, root logs in automatically and sees how to start the installer:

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
`[omarchy]` is first, as on Omarchy itself, because laptops need its builds of `alsa-ucm-conf` and firmware. So
whenever Omarchy also publishes a package, its build is the one you get. In a minimal install that's `alsa-ucm-conf`
and `expat`. Later it would also apply to Chromium, Firefox and about 120 others. Step 6 of the install lists them
from the live repos.

`sudo pacman -Syu` updates everything together. There's no separate kernel or firmware update. Partial updates
(`pacman -Sy` then installing one package) aren't supported on Arch.

## Laptops

Any Snapdragon laptop `linux-omarchy` has a device tree for boots with Omarchy's general setup. A laptop with a
`models/` folder also gets the initramfs modules and kernel options from a working install:

| Laptop | Settings | Tested |
|---|---|---|
| ASUS Zenbook A16 (UX3607OA) | `models/asus-zenbook-a16` (with the SSD Gen3 cap) | 2026-12-10, as a plain Arch next to Omarchy |

## Tests

Everything runs as a normal user (QEMU with KVM):

    bash test/make-test-disks.sh      # a 64 GiB disk laid out like Windows with 41 GiB free, and a full 16 GiB disk
    python3 test/vm-test.py refuse    # only the full disk: the installer must stop, and the disk must be unchanged
    python3 test/vm-test.py install   # install into the free space, boot it, unlock it, log in; Windows unchanged
    bash test/update-image.sh         # put this checkout's installer into the newest image, without a rebuild

`test/verify-disk.sh` records a checksum of every partition before a test and checks them after. The VM's serial
console goes to `build/test/<test>.log`.
