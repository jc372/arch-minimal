#!/usr/bin/env python3
"""The VM test: boot the live image in QEMU with a test disk, answer the installer as a person would on the
serial console, then boot the installed system and log in. Everything the VM prints goes to build/test/<name>.log.

  vm-test.py install    install into windows.img's unallocated space, then boot it, unlock it and log in
  vm-test.py refuse     only full.img attached: the installer must stop before changing anything

Runs as a normal user: QEMU with KVM, no root. The live image is attached read-only (snapshot), so it stays clean.
"""
import os, pty, re, select, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(HERE, "build", "test")
FIRMWARE = "/usr/share/edk2/aarch64/QEMU_EFI.fd"
PASSPHRASE = "disk-test-passphrase"
PASSWORD = "user-test-password"


class VM:
    def __init__(self, name, disks, live=True):
        image = sorted(f for f in os.listdir(os.path.join(HERE, "build")) if f.startswith("arch-minimal-") and f.endswith(".img"))[-1]
        vars_file = os.path.join(OUT, "vars.fd")
        if live:   # a fresh firmware store for each install, kept for the boot that follows
            shutil.copy("/usr/share/edk2/aarch64/QEMU_VARS.fd", vars_file)
        command = ["qemu-system-aarch64", "-machine", "virt,gic-version=3", "-accel", "kvm", "-cpu", "host",
                   "-smp", "4", "-m", "4G", "-serial", "stdio", "-monitor", "none",
                   "-drive", f"if=pflash,unit=0,format=raw,readonly=on,file={FIRMWARE}",
                   "-drive", f"if=pflash,unit=1,format=raw,file={vars_file}",
                   "-device", "qemu-xhci", "-device", "ramfb", "-display", "none", "-nic", "user,model=virtio-net-pci"]
        if live:
            command += ["-drive", f"if=none,id=live,format=raw,snapshot=on,file={os.path.join(HERE, 'build', image)}",
                        "-device", "usb-storage,drive=live,bootindex=0"]
        for index, disk in enumerate(disks):
            command += ["-drive", f"if=none,id=disk{index},format=raw,file={os.path.join(OUT, disk)}",
                        "-device", f"nvme,drive=disk{index},serial=test{index}" + ("" if live else ",bootindex=0")]
        self.log = open(os.path.join(OUT, f"{name}.log"), "ab")
        self.log.write(f"\n===== {time.ctime()} {' '.join(command)}\n".encode())
        master, slave = pty.openpty()
        self.process = subprocess.Popen(["taskset", "-c", "6-17"] + command, stdin=slave, stdout=slave, stderr=slave)
        os.close(slave)
        self.fd = master
        self.buffer = ""

    def expect(self, pattern, timeout=300):
        """Waits for the pattern in what the VM printed since the last match; returns the match."""
        deadline = time.time() + timeout
        regex = re.compile(pattern)
        while True:
            found = regex.search(self.buffer)
            if found:
                self.buffer = self.buffer[found.end():]
                return found
            left = deadline - time.time()
            if left <= 0 or self.process.poll() is not None:
                tail = self.buffer[-1500:]
                raise TimeoutError(f"waited for {pattern!r}; last output:\n{tail}")
            ready, _, _ = select.select([self.fd], [], [], min(left, 1))
            if ready:
                try:
                    data = os.read(self.fd, 65536)
                except OSError:
                    continue
                self.log.write(data)
                self.log.flush()
                text = re.sub(r"\x1b\][^\x07\x1b]*(\x07|\x1b\\)", "", data.decode(errors="replace"))   # shell integration codes
                self.buffer += re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", text)
                self.buffer = self.buffer[-200000:]

    def send(self, text):
        time.sleep(0.3)
        os.write(self.fd, text.encode())

    def answer(self, prompt, text, timeout=300):
        self.expect(prompt, timeout)
        self.send(text + "\r")

    def stop(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()


def esp_checksum(vm, when):
    """The Windows EFI partition's checksum as the VM sees it, logged with what is mounted, to find any writer."""
    vm.send(f"echo CHECK-{when}-$((6*7)) $(sha256sum /dev/nvme0n1p1 | cut -c1-16) $(findmnt -lno TARGET,SOURCE | grep -E 'nvme0n1p1|/efi' | tr '\\n' ' ') END\r")
    found = vm.expect(rf"CHECK-{when}-42 (\S+) (.*?) END\s", timeout=120)
    print(f"  Windows EFI partition, {when}: {found.group(1)}  mounted: {found.group(2).strip() or 'no'}", flush=True)
    return found.group(1)


def start_installer(vm, check=False):
    vm.expect(r"Start the installer:", timeout=240)
    vm.expect(r"root@arch-minimal", timeout=60)
    before = esp_checksum(vm, "before-install") if check else None
    vm.send("bash /root/arch-minimal/install.sh\r")
    return before


def install():
    verify("windows.img")
    vm = VM("install", ["windows.img"])
    try:
        before = start_installer(vm, check=True)
        vm.answer(r"Press Enter to continue", "")
        vm.answer(r"Omarchy channel \[stable\]", "")
        vm.answer(r"Arch Linux ARM from \[snapshot\]", "", timeout=120)
        vm.expect(r"Snapdragon device tree in use: no", timeout=300)
        vm.expect(r"largest unallocated space: 4\d GiB")
        vm.answer(r"Disk to install on \[nvme0n1\]", "")
        vm.answer(r"Encrypt the new system.*\[yes\]", "")
        vm.answer(r"Computer name \[arch\]", "testbox")
        vm.answer(r"Your user name \[user\]", "tester")
        vm.answer(r"Time zone \[", "UTC")
        vm.answer(r"Read the full list of \d+ packages first\?.*\[no\]", "", timeout=300)
        vm.answer(r"Type INSTALL", "INSTALL", timeout=120)
        vm.expect(r"Every existing partition is unchanged", timeout=120)
        vm.answer(r"Are you sure\? \(Type 'yes' in capital letters\)", "YES")
        vm.answer(r"Enter passphrase for", PASSPHRASE)
        vm.answer(r"Verify passphrase", PASSPHRASE, timeout=60)
        vm.answer(r"Enter passphrase for", PASSPHRASE, timeout=120)
        vm.answer(r"Press Enter to continue", "", timeout=300)
        vm.expect(r"9\. Download and install the packages")
        vm.answer(r"New password", PASSWORD, timeout=3600)
        vm.answer(r"Retype new password", PASSWORD, timeout=60)
        vm.expect(r"Firmware boot order before", timeout=900)
        vm.expect(r"Installed in the unallocated space", timeout=120)
        vm.expect(r"root@arch-minimal", timeout=60)
        after = esp_checksum(vm, "after-install")
        vm.send("poweroff\r")
        vm.process.wait(timeout=120)
    finally:
        vm.stop()
    print("install: finished" + ("" if after == before else "  (THE WINDOWS EFI PARTITION CHANGED DURING THE INSTALL)"), flush=True)
    verify("windows.img")

    vm = VM("first-boot", ["windows.img"], live=False)
    try:
        vm.answer(r"(?i)passphrase for", PASSPHRASE, timeout=300)
        vm.answer(r"testbox login:", "tester", timeout=300)
        vm.answer(r"Password:", PASSWORD, timeout=60)
        vm.expect(r"\$ ", timeout=60)
        vm.send("sudo -S true\r"); vm.answer(r"password for tester", PASSWORD, timeout=60)
        vm.send("sudo sha256sum /dev/nvme0n1p1 | cut -c1-16; findmnt -lno TARGET,SOURCE | grep -E 'nvme0n1p1|efi|boot'; echo ---; uname -r; findmnt -no SOURCE,FSTYPE /; systemctl is-system-running; echo login screen: $(systemctl is-active sddm); pacman -Q plasma-desktop chromium arch-apps; ls /etc/xdg/autostart/ | grep arch-apps; echo swap: $(swapon --noheadings --show=NAME,TYPE); arch-apps list | head -3; lsblk -o NAME,SIZE,PARTLABEL,FSTYPE; echo CHECKS-$((6*7))\r")
        found = vm.expect(r"(?s)([0-9a-f]{16}\s.*?)CHECKS-42\s", timeout=60)
        print("first boot, as the new system sees itself:\n" + "\n".join("  " + line for line in found.group(1).strip().splitlines()), flush=True)
        vm.expect(r"\$ ", timeout=60)
        vm.send("sudo poweroff\r")
        vm.process.wait(timeout=120)
    finally:
        vm.stop()
    print("first boot: logged in")
    verify("windows.img")


def refuse():
    vm = VM("refuse", ["full.img"])
    try:
        start_installer(vm)
        vm.answer(r"Press Enter to continue", "")
        vm.answer(r"Omarchy channel \[stable\]", "")
        vm.answer(r"Arch Linux ARM from \[snapshot\]", "", timeout=120)
        vm.expect(r"no disk has 32 GiB of unallocated space.*Nothing was changed", timeout=300)
        vm.expect(r"root@arch-minimal", timeout=60)
        vm.send("poweroff\r")
        vm.process.wait(timeout=120)
    finally:
        vm.stop()
    print("refuse: the installer stopped")
    verify("full.img")


def verify(disk):
    result = subprocess.run([os.path.join(HERE, "test", "verify-disk.sh"), "check", os.path.join(OUT, disk)], text=True, capture_output=True)
    print(result.stdout, end="", flush=True)
    if result.returncode:
        sys.exit(f"{disk}: an existing partition changed")


if __name__ == "__main__":
    {"install": install, "refuse": refuse}[sys.argv[1]]()
