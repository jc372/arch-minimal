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
  (`qcom_startup_fetch`) is turned off. It finds an archiso medium by UUID; this stick isn't archiso and doesn't carry
  that firmware. So an X1 or SC8280XP laptop whose ADSP firmware comes only from its maker's package keeps Omarchy's
  "legacy path" on the stick: plug orientation goes unreported for that session. X2/Glymur laptops don't need files.
- `qcom_early_startup.install` (their `early-startup-install`): no ISO filesystem module.
- `qcom-early-firmware.py`: unchanged.
