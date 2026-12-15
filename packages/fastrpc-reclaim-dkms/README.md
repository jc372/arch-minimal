# fastrpc-reclaim-dkms

The kernel's Qualcomm FastRPC driver (`drivers/misc/fastrpc.c`) with one fix, rebuilt by DKMS for each installed
kernel. FastRPC is how programs reach the Hexagon NPU, for example llama.cpp's Hexagon backend.

On the Zenbook A16 you install it from Apps & Helpers, with the rest of the NPU setup: **Hexagon NPU (Zenbook A16)**.
Building it by hand: `makepkg -si` here.

## The problem it fixes

When a program is interrupted while the NPU is working for it (Ctrl-C, `timeout`, `kill`), the driver keeps the
interrupted call. Each kept call holds a reference to the program's FastRPC session, so the session is never freed,
and neither is anything the program had mapped for the NPU: its buffers and its share of the NPU's address space.
They stay until the next reboot. After a few interrupted runs new programs can't map their buffers, and
`journalctl -k` says `failed to map buffer`.

## The fix

`fastrpc-reclaim-pending.patch`: when the program's file is closed and the DSP has confirmed that it released the
program's process, the driver drops the references those interrupted calls still hold, so the session and its
mappings are freed as usual. A flag set under the channel lock decides who drops the reference that the DSP's reply
would have dropped, so a reply arriving late and the cleanup can't both drop it. A late reply for a cleaned-up call
is ignored.

Checked on the Zenbook A16 (Snapdragon X2 Elite, kernel 7.3.6): 15 consecutive Llama 3.2 1B runs and 5 consecutive
Qwen3.6-35B-A3B runs on four NPU sessions (about 105 GB of mappings in all) with no mapping failure; the stock driver
failed after about 8 runs. A Qwen3.6 run stopped with Ctrl-C in the middle of generating exited within 2 s, its
memory came back, the NPU kept running, and the next run worked.

Interrupting a program can still leave its NPU work unfinished: the fix frees the memory, it doesn't make
interruption safe for the program's results.

## Kernels it builds for

`fastrpc.c` here is the one from Linux stable 7.3.6, downloaded from kernel.org and checked against its SHA-256, so
the package only builds for 7.3.6 kernels (`BUILD_EXCLUSIVE_KERNEL`). On any other kernel DKMS skips it, the kernel's
own driver is used, and the leak is back. The PKGBUILD says how to move it to a new kernel.

## With Omarchy's packages

[omarchy]'s `fastrpc` (the userspace library and daemons) carries patches for the A16's "Queue Monitor" DSP firmware
([qualcomm/fastrpc#377](https://github.com/qualcomm/fastrpc/issues/377)) and frees a program's mappings when it exits
normally. Its `asus-zenbook-a16-firmware` installs the NPU's DSP shells from 1.312.4500.0-6. This package covers the
case they can't: a program that is interrupted.

## License

GPL-2.0-only, like the kernel file it changes.
