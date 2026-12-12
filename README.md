# arch-minimal

A plain-text installer for a minimal Arch Linux ARM on Snapdragon laptops. One script, `install.sh`, that you can read
top to bottom: it says what it is about to do, prints every command before running it, and keeps a log.

You get the base system, your laptop's kernel, device trees and firmware, the Limine bootloader, NetworkManager, sudo
and one user. No desktop: other tools add that later.

**Status:** first draft, not yet run on a real install. The bootable USB image isn't built yet (see Next).

## Run it

From a live Arch Linux ARM system with network (the USB image, when it exists):

    DRY_RUN=1 bash install.sh   # every question and every command, nothing changed
    bash install.sh             # the install: it erases the disk you choose, after you type ERASE

## Where everything comes from

| Piece | From |
|---|---|
| Kernel `linux-omarchy`, device trees, `systemd-stub-omarchy` | Omarchy's package repo, `[omarchy]` |
| Snapdragon firmware (`linux-firmware-qcom`, Wi-Fi board data) and laptop support packages | `[omarchy]` |
| Limine and `limine-mkinitcpio-hook` | Their upstream projects, built by Omarchy |
| Everything else: `base`, systemd, pacman, NetworkManager, ... | Arch Linux ARM: `[core]`, `[extra]`, `[alarm]` |
| Initramfs modules and kernel options for each laptop | `models/<laptop>/`, copied from a working install |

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

| Laptop | Settings | Tested |
|---|---|---|
| ASUS Zenbook A16 (UX3607OA) | `models/asus-zenbook-a16` | 2026-12-10, as a plain Arch next to Omarchy |

Omarchy publishes support packages for others too (Surface Laptop 7 and 8, Surface Pro 11, Galaxy Book4 Edge 14,
and more). Each needs a `models/` folder with its device tree and kernel options before this installer will use it.

## Next

1. Run `DRY_RUN=1` from a live system, then a real install in the ARM VM, then on the A16.
2. The bootable USB image: Arch Linux ARM, `[omarchy]`'s kernel and device trees, Wi-Fi firmware, and this repo.
3. Dual boot: install into free space next to Windows instead of erasing the disk.
