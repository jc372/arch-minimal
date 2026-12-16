# Licensing and redistribution compliance

This is the working procedure for keeping bootaarch's ISO redistribution compliant. It is a process, not legal
advice; unresolved items are kept visible as `PENDING` so a release cannot silently ship them.

## What the build produces

`bash build-image.sh --release` assembles `build/compliance/` from the finished live system:

| File | Contents |
|---|---|
| `package-manifest.txt` | `pacman -Q` of the ISO's root: name and version of every installed package |
| `licenses/packages.tsv` | name, version, declared license of every installed package |
| `licenses/system/` | every package's `/usr/share/licenses` texts |
| `licenses/firmware/` | every license/notice document found inside the staged OEM firmware packages |
| `firmware-inventory.tsv` | each staged firmware package: name, version, sha256 of the archive, URL, declared license |
| `SOURCE_INVENTORY.tsv` | corresponding-source URL for every copyleft package, joined from `compliance/source-inventory.tsv` |
| `THIRD_PARTY_NOTICES.txt` | `THIRD_PARTY_NOTICES.md` plus this build's package and firmware lists |
| `approved-firmware.tsv` | copy of the approval list used for this build |

The same directory is copied into the ISO at `/usr/share/bootaarch/compliance/`, and a dated copy stays at
`build/compliance-<date>/` next to the ISO for upload with the release.

`tools/compliance-check.sh check DIR ISO [--release]` runs as the last build step. It validates the artifact itself:
the file must be an ISO9660 image with an El Torito boot record, and it must contain the compliance record at
`/bootaarch-compliance` matching `DIR` byte for byte (build-image.sh copies it there before making the ISO). It then
checks the embedded record: package manifest, licence texts, a firmware inventory with at least one package row, an
approved sha256 for every firmware package, and a non-PENDING corresponding-source entry for every copyleft package
(detecting SPDX expressions such as `(GPL-2.0-only AND MIT)` as well as plain names). Without `--release` findings
are reported and the image is stamped **NOT CLEARED FOR PUBLIC REDISTRIBUTION** (exit 0 unless the ISO/record is
structurally invalid). With `--release` any finding fails, source URLs must return HTTP 200, and the ISO must be
named `bootaarch-<YYYYMMDD>.iso`.

## Approving an OEM firmware package

Firmware packages from Omarchy's `[omarchy]` repository are redistributed only after review:

1. Run a build with `BOOTAARCH_PRINT_APPROVAL_ROWS=1 bash build-image.sh` (it prints rows with status
   `PENDING-REVIEW`).
2. For each package, inspect its files (extract `.PKGINFO`, `usr/share/licenses`, `usr/share/doc`) and record the
   manufacturer's redistribution terms. Do not approve a package on the assumption that Omarchy's MIT license covers
   it, and do not approve one whose own comment says only its maker may distribute it unless the terms are checked
   and recorded.
3. Add a row to `compliance/approved-firmware.tsv`: `sha256<TAB>pkgname<TAB>pkgver<TAB>approved`, and name the
   evidence in the commit message.
4. A new package version has a new sha256 and needs its own review.

## Corresponding source (GPL/LGPL and other copyleft)

Every installed package whose declared license is copyleft needs a row in `compliance/source-inventory.tsv`
pointing at the corresponding source for the exact shipped version. Arch Linux ARM packages: pin the source
tarball from the package's build recipe in the Arch Linux ARM PKGBUILD tree. Omarchy kernel/systemd-stub packages:
publish the matching source or arrange a mirror before the first public release; they are `PENDING` today, so
`--release` is blocked until that is resolved. A release folder should also carry the compliance directory and any
source archives made available alongside the ISO.

## Naming and branding

- Old artifacts published as `arch-minimal-*` are legacy and should be migrated to bootaarch branding before any
  new public release.
- bootaarch's README carries a non-affiliation statement; keep support requests on this repository's tracker, not
  in Arch or Omarchy channels.
- Trademark questions about the name "bootaarch" go to Arch's trademark team before public announcements.

## Known open items

- [ ] Audit each staged OEM firmware package's redistribution rights and populate `approved-firmware.tsv`.
- [ ] Publish corresponding source for the shipped `linux-omarchy`, `linux-omarchy-dtbs` and `systemd-stub-omarchy`
      versions and fill those rows in `compliance/source-inventory.tsv`.
- [ ] Populate Arch Linux ARM copyleft package source rows (`--release` names any that remain PENDING).
- [ ] Retire legacy `arch-minimal` download names (SourceForge) in favour of bootaarch-branded hosting; see
      [release-hosting.md](release-hosting.md) and `tools/publish-release.sh`.
- [ ] Confirm with Omarchy whether third-party distributions are welcome to use their repositories/mirrors.
