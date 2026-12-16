# Third-party notices and redistribution

bootaarch is an independent project. It is not affiliated with, endorsed by, or supported by Arch Linux, Arch Linux
ARM, or Omarchy. bootaarch's own files are MIT licensed (see `LICENSE`).

A bootaarch ISO bundles software and firmware built by others. Each component remains under its own license, and
its license and copyright notices are retained. This file is the repository-level summary; every build also
generates a complete per-release record (installed package versions, their declared licenses, collected license
texts, and corresponding-source locations) and ships it inside the ISO under
`/usr/share/bootaarch/compliance/`.

## Components

| Component | Where it comes from | License / terms | Redistribution status |
|---|---|---|---|
| Arch Linux ARM packages | Arch Linux ARM `core`, `extra`, `alarm` repositories | Declared per package in package metadata; license texts collected from `/usr/share/licenses` into the ISO's `licenses/` directory | Shipped as unmodified upstream packages with their signatures; corresponding-source pointers recorded per release in `SOURCE_INVENTORY.tsv` |
| Omarchy packages (`linux-omarchy`, `linux-omarchy-dtbs`, `systemd-stub-omarchy`) | Omarchy `[omarchy]` repository | The Linux kernel and device trees are GPL-2.0; `systemd-stub-omarchy` follows systemd's LGPL-2.1; Omarchy's own scripts are MIT | **Corresponding-source publication for these binaries is PENDING and must be completed before a public release** (see `compliance/source-inventory.tsv`) |
| Omarchy-derived files in this repo | `files/qcom/` (MIT, © 2026 Anton Hvornum, from `omacom/omarchy-iso`), `files/snapdragon/LICENSE-omarchy-MIT` (MIT, © David Heinemeier Hansson), Snapdragon kernel command-line and device-tree selection logic | MIT | Distributed with their notices, as required by MIT |
| Vivobook S15 audio overlay | `files/vivobook-s15-audio/` | BSD-3-Clause, © 2023 Qualcomm Innovation Center and © 2024 Xilin Wu (`files/vivobook-s15-audio/LICENSE`) | Distributed with its notice |
| Per-laptop OEM firmware packages | Omarchy `[omarchy]` per-laptop `*-firmware` packages | Declared in each package's metadata (`UNKNOWN` where absent); license/notice texts preserved in `firmware-licenses/` | **Redistributed only when the exact package (sha256) is listed as `approved` in `compliance/approved-firmware.tsv`.** The approval list starts empty: packages whose redistribution terms have not been verified are excluded from release builds |
| `fastrpc-reclaim-dkms` | Built in this repo (`packages/fastrpc-reclaim-dkms/`) | GPL-2.0-only, built from version-pinned upstream sources with checksums and a public patch | Source is in this repository |

## What a release must satisfy

`bash build-image.sh --release` is fail-closed and stops unless:

1. every staged OEM firmware package matches an `approved` row (by sha256) in `compliance/approved-firmware.tsv`;
2. every installed copyleft-licensed package has a corresponding-source entry in `compliance/source-inventory.tsv`
   that is not `PENDING` and whose URL responds;
3. the assembled compliance directory contains the package manifest, license texts, firmware inventory, source
   inventory and the generated notices;
4. the ISO filename matches `bootaarch-<YYYYMMDD>.iso`.

Development builds without `--release` warn that they are **not cleared for public redistribution**.

## Trademarks

"Arch", "Arch Linux" and "Arch Linux ARM" are trademarks of their respective owners; bootaarch uses those names
only to describe what its packages are built from. "Omarchy" is credited descriptively for the Snapdragon kernel,
firmware and hardware support that bootaarch depends on. See `docs/compliance.md`.
