# Publishing releases (moving off SourceForge)

`build-image.sh --release` produces three things beside each other in `build/`:

- `bootaarch-YYYYMMDD.iso`
- `bootaarch-YYYYMMDD.iso.sha256`
- `compliance-YYYYMMDD/` (package manifest, licence texts, firmware inventory, source inventory, third-party notices)

`tools/publish-release.sh` uploads them together once the compliance gate passes.

## Object storage layout (Cloudflare R2)

| Bucket | Custom domain (suggested) | Contents |
|---|---|---|
| `thinhammer-downloads` | `downloads.thinhammer.com` | `bootaarch/releases/<date>/` ISO, checksum, `compliance/`, `sources/`; `bootaarch/LATEST` |
| `thinhammer-packages` | `packages.thinhammer.com` | Thinhammer's own signed packages (later) |
| `thinhammer-mirror` | `mirror.thinhammer.com` | mirrored upstream packages once their redistribution terms are recorded (later) |

Start with the downloads bucket only. Keeping downloads, package repository and mirror in separate buckets keeps
access rules and retention independent.

## One-time setup

1. Create the bucket and connect a custom domain (Cloudflare dashboard → R2 → bucket → Settings → Custom domain).
2. Create an R2 API token limited to that bucket (Object Read & Write), then configure an rclone remote named `r2`
   (`rclone config`, provider Cloudflare, S3 endpoint `https://<accountid>.r2.cloudflarestorage.com`).
3. Retention: upload the newest 3–5 releases, then remove older `releases/<date>/` prefixes. Keep `compliance/`
   and `sources/` as long as the corresponding ISO is offered.
4. Stay off SourceForge only after `downloads.thinhammer.com` serves a release end to end: keep SourceForge in place
   as a secondary path for the existing `arch-minimal` artifacts until the new URL is verified, then retire it.

## Publishing a release

```sh
bash build-image.sh --release
tools/publish-release.sh build/bootaarch-20261216.iso            # dry run first: add --dry-run
sha256sum -c build/bootaarch-20261216.iso.sha256
curl -fsIL https://downloads.thinhammer.com/bootaarch/releases/20261216/bootaarch-20261216.iso
```

`publish-release.sh` refuses to upload if `tools/compliance-check.sh check .../compliance-<date> ISO --release`
fails, so an ISO without approved firmware or unresolved corresponding-source entries cannot be published. Set
`SOURCES_DIR=dir` to attach corresponding-source archives as `releases/<date>/sources/`.

Also attach the ISO, checksum and a link to `compliance/` on the GitHub release; the README download links should
point at `downloads.thinhammer.com` once the first release is live there.

## Before retiring SourceForge

- [ ] Publish the first bootaarch-branded release to R2 and verify downloads, checksum and the in-ISO
      `/usr/share/bootaarch/compliance/` directory.
- [ ] Decide the fate of the old `arch-minimal-20261213.iso` artifacts: re-host under bootaarch branding with a
      compliance record and sources, or withdraw them. Leaving them as-is leaves a public ISO without a compliance
      record and with the old name.
- [ ] Update README download links and archive/redirect the SourceForge project page.
- [ ] Keep the `arch-minimal` GitHub repository redirect in place so old links keep resolving.

## Cost

R2 storage is cheap (around $0.015/GB/month at current pricing, with a 10 GB free tier); download egress is free.
Files over 512 MB (every ISO) are served from the bucket directly rather than Cloudflare's edge cache, still without
egress charges. A handful of 4 GB ISOs retained costs cents per month.


## Omarchy mirror (open packages only)

`tools/mirror-omarchy.sh` publishes the openly licensed `[omarchy]` packages bootaarch needs to
`$R2_REMOTE/$MIRROR_PREFIX/<channel>/aarch64` (default `r2:thinhammer-mirror/omarchy/`, served as `https://mirror.thinhammer.com/omarchy/`):

- packages and their `.sig` files, byte-identical to upstream, verified against Omarchy's keyring (`gpgv`) and the
  db's sha256/size
- a filtered `omarchy.db`/`omarchy.db.tar.gz` with only the mirrored packages (unsigned; clients keep
  `SigLevel = Required DatabaseOptional`)
- `sources/<pkg>/<ver>/`: the recipe archive from omarchy-pkgs at the verified commit (patches included), the upstream
  source tarball where the recipe downloads one, and `SOURCE-MANIFEST.txt` with hashes. Recipe mappings live in
  `compliance/omarchy-recipes.tsv`; the script verifies the recipe at that commit declares the same pkgver/pkgrel as
  the mirrored package and refuses to upload on mismatch or when no mapping exists (no binaries without source)
- `SHA256SUMS`, `SOURCES.sha256`, `PROVENANCE.txt` (versions, licences, sha256), `SOURCES.txt`, `MIRROR-README.txt`

Default set: `linux-omarchy`, `linux-omarchy-dtbs`, `systemd-stub-omarchy`, `omarchy-keyring` (~198 MB binaries plus
their sources). Packages whose `.PKGINFO` declares `LicenseRef-*` (all `*-firmware` packages) are refused. The mirror
is live at https://mirror.thinhammer.com/omarchy/stable/aarch64/ with matching recipe commits and corresponding-source
archives published alongside (see PROVENANCE.txt and sources/).

Wiring the ISO to prefer the mirror (second fallback Server still Omarchy) comes after a pacman test against this
URL; see `pacman.conf` / `install.sh`.
