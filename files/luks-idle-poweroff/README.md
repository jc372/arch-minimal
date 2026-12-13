# Power off at an unattended passphrase prompt

If nobody types the disk passphrase within 5 minutes, the laptop powers off instead of showing the prompt for
hours. After a crash the laptop restarts on its own and waits there: on an OLED panel a static screen burns in.

- `hooks/luks-idle-poweroff`, `install/luks-idle-poweroff`: for the busybox initramfs (`encrypt`, `cryptdevice=`),
  as the Zenbook A16 boots. Goes before `encrypt` in HOOKS. `luks_timeout=SECONDS` on the kernel command line
  changes the wait. Its cleanup hook stops the timer once the root is open.
- `install/sd-luks-idle-poweroff` with the timer and service: for the systemd initramfs (`sd-encrypt`). The service
  skips the power-off once `/dev/mapper/<name>` exists, and leaving the initramfs stops the timer.

`install.sh` puts them in `/etc/initcpio/` and adds the hook when it encrypts the disk.
