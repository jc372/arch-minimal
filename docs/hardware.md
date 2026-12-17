# Snapdragon laptop compatibility

What works on each Snapdragon laptop under Linux, as reported by the people who ran it. Reports from any
distribution are welcome, not only bootaarch: the kernel, device tree and firmware matter more than the
distribution, and every row says what it ran.

**Add your laptop:** run [`tools/hardware-report.sh`](../tools/hardware-report.sh) on it (it only reads your system and
leaves out serial numbers, addresses and names), check what it found, and open the link it prints. Or fill in the
[hardware report form](https://github.com/thinhammer/bootaarch/issues/new?template=hardware-report.yml) by hand.

**Key:** ✅ works · ⚠️ partial or unreliable (see notes) · ❌ doesn't work · ➖ not tested

## Laptops

| Laptop | SoC | Boot | Display | Sound | Battery | Wi-Fi | Bluetooth | Webcam | Suspend | Ext. display | Last tested |
|---|---|---|---|---|---|---|---|---|---|---|---|
| [ASUS Zenbook A16 (UX3607OA)](#asus-zenbook-a16-ux3607oa) | X2 Elite | ✅ | ✅ | ➖ | ➖ | ➖ | ➖ | ➖ | ⚠️ | ➖ | 2026-12-16 |
| [ASUS Vivobook S15 (S5507QA)](#asus-vivobook-s15-s5507qa) | X Plus (X1P-42-100) | ✅ | ✅ | ✅ | ✅ | ➖ | ➖ | ➖ | ➖ | ➖ | 2026-12-13 |

## Details

### ASUS Zenbook A16 (UX3607OA)

- **SoC:** Snapdragon X2 Elite (`qcom,glymur`) · **Device tree:** `asus,zenbook-a16-ux3607oa`
- **Ran:** arch-minimal ISO 2026-12-13, `linux-omarchy`, KDE Plasma (Wayland)
- **Tested by:** [@jc372](https://github.com/jc372) on 2026-12-13: graphical install alongside Windows, replacing an
  existing installation's partitions, boot and Plasma login.
- **Also ran:** bootaarch ISO 2026-12-16, built on Windows: booted from USB and installed ([@jc372](https://github.com/jc372)).
- **Notes:**
  - The SSD can freeze at PCIe Gen4. bootaarch's device tree limits the link to Gen3.
  - Suspend and resume can fail now and then.
  - The NPU works with bootaarch's [FastRPC driver fix](../packages/fastrpc-reclaim-dkms/README.md), set up by
    Jigs.

### ASUS Vivobook S15 (S5507QA)

- **SoC:** Snapdragon X Plus X1P-42-100 (`qcom,x1p42100`) · **Device tree:** `asus,vivobook-s15-x1p4`
- **Ran:** arch-minimal ISO 2026-12-13, `linux-omarchy`, KDE Plasma (Wayland)
- **Tested by:** [@jc372](https://github.com/jc372) on 2026-12-13: install from the ISO, boot, sound, battery reporting.
- **Notes:**
  - Sound needs the signed ADSP firmware from ASUS's driver package and a device-tree overlay. The installer
    downloads and checks both; without them sound and battery reporting may not work.
  - The GPU's zap shader must be in the boot image, or the screen comes up garbled. bootaarch includes it.

## How a report becomes a row

Each [hardware report](https://github.com/thinhammer/bootaarch/issues?q=label%3Ahardware-report) becomes a row and a
details section here, with a link back to the issue. When reports for one laptop disagree, the newest one wins, and
the notes say what changed (a kernel update, new firmware). Rows older than six months without a new report are
marked as such.
