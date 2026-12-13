# Snapdragon early startup, from Omarchy

These files come from Omarchy's ISO builder, `omacom/omarchy-iso` `builder/qualcomm/` (commit 8942f19, 2026-12-09),
MIT license (`LICENSE` here). They go only into the USB stick's boot image.

On a Snapdragon laptop the stick's initramfs starts the processor that reports USB-C plug orientation (the SOCCP on
X2/Glymur, the ADSP on X1 and SC8280XP) *before* it looks for the stick. Without that, USB-C sticks can run at USB 2
speed, work in only one orientation, or reset mid-boot when that processor starts later. On anything else, a VM
included, the hook does nothing. Omarchy's README for these files explains it in full:
https://github.com/omacom/omarchy-iso/blob/master/builder/qualcomm/README.md

Changes from Omarchy's copies, and why:

- `qcom_early_startup.hook` (their `early-startup`): the step that copies laptop-maker ADSP firmware from the ISO
  (`qcom_startup_fetch`) finds the ISO by its label (`archisolabel`) when the boot options give no
  `archisosearchuuid`, as this ISO's don't. The ISO carries every laptop's ADSP firmware in
  `arch/aarch64/qcom-firmware` (tools/model-firmware.sh `early`), so an X1 or SC8280XP laptop whose ADSP firmware
  comes only from its maker's package gets USB-C plug orientation on the stick too. Without it, a stick on such a
  laptop can fail to come up at all ("Error while assigning device slot ID", seen on a Vivobook S15, 2026-12-13).
- `qcom_early_startup.hook`: when the firmware doesn't start (it crashes or times out), the boot goes on to look for
  the stick instead of refusing to (`qcom_startup_degrade`). On a Vivobook S15 the laptop's firmware refused the
  ADSP image (error -22) while its USB-A port worked without it (2026-12-13).
- `qcom_early_startup.install` (their `early-startup-install`): no ISO filesystem module.
- `qcom-early-firmware.py`: unchanged.
