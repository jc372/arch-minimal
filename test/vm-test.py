#!/usr/bin/env python3
"""The VM test: boot the live image in QEMU with a test disk, answer the installer as a person would on the
serial console, then boot the installed system and log in. Everything the VM prints goes to build/test/<name>.log.

  vm-test.py install    install into windows.img's unallocated space, then boot it, unlock it and log in
  vm-test.py refuse     only full.img attached: the installer must stop before changing anything
  vm-test.py blank      as in Virtual Machine Manager: the ISO in a CD drive and a blank 40 GiB disk, which the
                        installer gives a GPT partition table, then boot it, unlock it and log in
  vm-test.py replace    then: install again over that install, deleting only it (type DELETE); boot, log in
  vm-test.py erase      then: erase that disk whole and install (type DELETE and its name); boot, log in
  vm-test.py gui        the same, through the graphical installer on the VM's screen: typed on its keyboard and
                        clicked with its pointer; screenshots go to build/test/gui-*.png

Runs as a normal user: QEMU with KVM, no root. The live image is attached read-only (snapshot), so it stays clean.
"""
import json, os, pty, re, select, shutil, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(HERE, "build", "test")
FIRMWARE = "/usr/share/edk2/aarch64/QEMU_EFI.fd"
PASSPHRASE = "disk-test-passphrase"
PASSWORD = "user-test-password"


class VM:
    def __init__(self, name, disks, live=True, cdrom=False, screen=False, fresh_vars=True):
        image = sorted(f for f in os.listdir(os.path.join(HERE, "build")) if f.startswith("arch-minimal-") and f.endswith(".iso"))[-1]
        vars_file = os.path.join(OUT, "vars.fd")
        if live and fresh_vars:   # a fresh firmware store for each install, kept for the boot that follows
            shutil.copy("/usr/share/edk2/aarch64/QEMU_VARS.fd", vars_file)
        command = ["qemu-system-aarch64", "-machine", "virt,gic-version=3", "-accel", "kvm", "-cpu", "host",
                   "-smp", "4", "-m", "4G", "-serial", "stdio", "-monitor", "none",
                   "-drive", f"if=pflash,unit=0,format=raw,readonly=on,file={FIRMWARE}",
                   "-drive", f"if=pflash,unit=1,format=raw,file={vars_file}",
                   "-device", "qemu-xhci", "-display", "none", "-nic", "user,model=virtio-net-pci"]
        self.qmp = None
        if screen:   # as Virtual Machine Manager: a virtio GPU, a USB keyboard and pointer, and QEMU's control socket
            self.qmp_path = os.path.join(OUT, f"{name}.qmp")
            if os.path.exists(self.qmp_path):
                os.remove(self.qmp_path)
            command += ["-device", "virtio-gpu-pci", "-device", "usb-kbd", "-device", "usb-tablet",
                        "-qmp", f"unix:{self.qmp_path},server=on,wait=off"]
        else:
            command += ["-device", "ramfb"]
        if live and cdrom:   # as Virtual Machine Manager attaches install media: a CD drive on virtio-scsi
            command += ["-device", "virtio-scsi-pci,id=scsi",
                        "-drive", f"if=none,id=live,format=raw,media=cdrom,readonly=on,file={os.path.join(HERE, 'build', image)}",
                        "-device", "scsi-cd,bus=scsi.0,drive=live,bootindex=0"]
        elif live:           # as a USB stick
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

    # The screen, keyboard and pointer, through QEMU's control socket (QMP).
    def control(self, command, **arguments):
        if self.qmp is None:
            for _ in range(50):
                if os.path.exists(self.qmp_path):
                    break
                time.sleep(0.2)
            self.qmp = socket.socket(socket.AF_UNIX)
            self.qmp.connect(self.qmp_path)
            self.qmp_file = self.qmp.makefile("rw")
            self.qmp_file.readline()
            self.control("qmp_capabilities")
        self.qmp_file.write(json.dumps({"execute": command, "arguments": arguments}) + "\n")
        self.qmp_file.flush()
        while True:
            reply = json.loads(self.qmp_file.readline())
            if "return" in reply or "error" in reply:
                if "error" in reply:
                    raise RuntimeError(f"{command}: {reply['error']}")
                return reply["return"]

    def screenshot(self, name):
        path = os.path.join(OUT, f"gui-{name}.png")
        self.control("screendump", filename=path, format="png")
        print(f"  screenshot {path}", flush=True)

    KEYS = {"-": "minus", " ": "spc", "\t": "tab", "\n": "ret", ".": "dot", "/": "slash", "_": "minus"}

    def type(self, text):
        for ch in text:
            name = self.KEYS.get(ch, ch.lower())
            keys = [{"type": "qcode", "data": name}]
            if ch.isupper() or ch == "_":
                keys.insert(0, {"type": "qcode", "data": "shift"})
            # A 30 ms press, then a pause: QEMU holds a key 100 ms by default, and a key sent while the last one is
            # still down can be lost (a lost Tab put the next field's text in the wrong field).
            self.control("send-key", keys=keys, **{"hold-time": 30})
            time.sleep(0.12)

    def key(self, *names):
        self.control("send-key", keys=[{"type": "qcode", "data": n} for n in names], **{"hold-time": 30})
        time.sleep(0.4)

    def click(self, x, y, width=1280, height=800):
        """A click at a point of the screen, with the USB tablet (absolute, like Virtual Machine Manager's pointer)."""
        events = [{"type": "abs", "data": {"axis": "x", "value": int(x * 32767 / width)}},
                  {"type": "abs", "data": {"axis": "y", "value": int(y * 32767 / height)}}]
        self.control("input-send-event", events=events)
        time.sleep(0.3)
        for down in (True, False):
            self.control("input-send-event", events=[{"type": "btn", "data": {"down": down, "button": "left"}}])
            time.sleep(0.1)
        time.sleep(0.5)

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


def unlock(vm, name):
    """Types the disk passphrase on the VM's keyboard, as a person would: Plymouth draws the prompt on the screen.
    A screenshot of the screen at that moment goes to build/test/<name>-passphrase.png. Typed once the boot has had
    time to reach the prompt, and again if the login prompt doesn't follow (LUKS allows a few tries)."""
    time.sleep(45)
    path = os.path.join(OUT, f"{name}-passphrase.png")
    vm.control("screendump", filename=path, format="png")
    print(f"  screenshot {path}", flush=True)
    for attempt in range(3):
        vm.type(PASSPHRASE + "\n")
        try:
            vm.expect(r"(?=\S+ login:)", timeout=120)   # a lookahead: the caller still finds the login prompt
            return
        except TimeoutError:
            print(f"  no login prompt after passphrase attempt {attempt + 1}", flush=True)
    raise TimeoutError("the disk didn't unlock with the passphrase typed on the keyboard")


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

    vm = VM("first-boot", ["windows.img"], live=False, screen=True)
    try:
        unlock(vm, "first-boot")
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


def text_install(mode):
    """The text installer from the ISO in a CD drive, onto build/test/blank.img:
      blank    a new blank 40 GiB disk
      replace  the disk as the last test left it: its previous install's two partitions are picked, deleted and
               installed over (type DELETE)
      erase    the same disk, erased whole (type DELETE and its name)
    Then boot it, unlock it on the screen's keyboard, and log in. For replace and erase the firmware's boot entries
    are kept from the last test, to check that the deleted install's entry goes with it."""
    disk = os.path.join(OUT, "blank.img")
    if mode == "blank":
        if os.path.exists(disk):
            os.remove(disk)
        subprocess.run(["truncate", "-s", "40G", disk], check=True)
    vm = VM(f"{mode}-install", ["blank.img"], cdrom=True, fresh_vars=(mode == "blank"))
    try:
        start_installer(vm)
        vm.answer(r"Press Enter to continue", "")
        vm.answer(r"Omarchy channel \[stable\]", "")
        vm.answer(r"Arch Linux ARM from \[snapshot\]", "", timeout=120)
        vm.expect(r"Snapdragon device tree in use: no", timeout=300)
        if mode == "blank":
            vm.expect(r"blank: nothing on it, 40 GiB")
            vm.answer(r"Disk to install on \[nvme0n1\]", "")
            vm.expect(r"nvme0n1 is blank\. A laptop's own disk never is")
        else:
            vm.expect(r"pick\s+nvme0n1p1 .*ARCH_EFI")
            vm.expect(r"pick\s+nvme0n1p2 .*ARCH_ROOT")
            vm.expect(r"erase: possible")
            vm.answer(r"Disk to install on \[nvme0n1\]", "")
            vm.answer(r"How to install on nvme0n1 \(pick, erase\): ", "pick" if mode == "replace" else mode)
            if mode == "replace":
                vm.answer(r"Partitions to install over", "nvme0n1p1 nvme0n1p2")
            vm.expect(r"WARNING: THIS DELETES DATA")
            vm.answer(r"Type DELETE to delete it", "DELETE")
            if mode == "erase":
                vm.answer(r"To be sure: type the disk's name, nvme0n1", "nvme0n1")
        vm.answer(r"Encrypt the new system.*\[yes\]", "")
        vm.answer(r"Computer name \[arch\]", "testbox")
        vm.answer(r"Your user name \[user\]", "tester")
        vm.answer(r"Time zone \[", "UTC")
        vm.answer(r"Read the full list of \d+ packages first\?.*\[no\]", "", timeout=300)
        vm.expect({"blank": r"is blank: it gets an empty GPT partition table first", "erase": r"nvme0n1 IS ERASED",
                   "replace": r"DELETED: /dev/nvme0n1p1 /dev/nvme0n1p2"}[mode], timeout=120)
        vm.answer(r"(?i)type INSTALL", "INSTALL", timeout=120)
        vm.expect({"blank": r"An empty GPT partition table on the blank disk", "erase": r"An empty GPT partition table on the erased disk",
                   "replace": r"every other partition is unchanged"}[mode], timeout=60)
        vm.answer(r"Are you sure\? \(Type 'yes' in capital letters\)", "YES", timeout=120)
        vm.answer(r"Enter passphrase for", PASSPHRASE)
        vm.answer(r"Verify passphrase", PASSPHRASE, timeout=60)
        vm.answer(r"Enter passphrase for", PASSPHRASE, timeout=120)
        vm.answer(r"Press Enter to continue", "", timeout=300)
        vm.expect(r"9\. Download and install the packages")
        vm.answer(r"New password", PASSWORD, timeout=3600)
        vm.answer(r"Retype new password", PASSWORD, timeout=60)
        vm.expect(r"Installed (in|on|where)", timeout=900)
        vm.expect(r"root@arch-minimal", timeout=60)
        # The live system's changes are in memory: the packages must have gone to the new disk, not there.
        vm.send("echo COW-$((6*7)) $(df -m --output=used /run/archiso/cowspace | tail -1) END\r")
        print(f"  live system's memory used for changes: {vm.expect(r'COW-42 (\d+) END', timeout=60).group(1)} MiB", flush=True)
        vm.send("poweroff\r")
        vm.process.wait(timeout=120)
    finally:
        vm.stop()
    print(f"{mode}: installed", flush=True)

    vm = VM(f"{mode}-first-boot", ["blank.img"], live=False, screen=True)
    try:
        unlock(vm, f"{mode}-first-boot")
        vm.answer(r"testbox login:", "tester", timeout=300)
        vm.answer(r"Password:", PASSWORD, timeout=60)
        vm.expect(r"\$ ", timeout=60)
        vm.send("echo BOOTED-$((6*7)) $(findmnt -no FSTYPE /) $(systemctl is-active sddm) ENTRIES=$(efibootmgr | grep -ci 'limine_aa64.efi'); lsblk -o NAME,SIZE,PARTLABEL /dev/nvme0n1\r")
        booted = vm.expect(r"(?s)BOOTED-42 (.*?)\$ ", timeout=60).group(1).strip()
        print("first boot: " + booted, flush=True)
        if "ENTRIES=1" not in booted:
            sys.exit(f"{mode}: expected one firmware boot entry for Limine, the old one removed")
        vm.send("sudo -S poweroff\r"); vm.answer(r"password for tester", PASSWORD, timeout=60)
        vm.process.wait(timeout=120)
    finally:
        vm.stop()
    print(f"{mode}: logged in")


def gui():
    disk = os.path.join(OUT, "blank.img")
    if os.path.exists(disk):
        os.remove(disk)
    subprocess.run(["truncate", "-s", "40G", disk], check=True)
    for old in os.listdir(OUT):
        if old.startswith("gui-") and old.endswith(".png"):
            os.remove(os.path.join(OUT, old))
    vm = VM("gui-install", ["blank.img"], cdrom=True, screen=True)
    try:
        vm.expect(r"Start the installer:", timeout=240)     # the serial console: text, as before
        vm.expect(r"root@arch-minimal", timeout=60)
        vm.send("until pgrep -f bin/arch-minimal-installer-gui >/dev/null; do sleep 1; done; echo GUI-$((6*7))\r")
        vm.expect(r"GUI-42", timeout=120)
        time.sleep(6)
        vm.screenshot("1-welcome")
        vm.click(1190, 761)                                 # Start, with the pointer
        time.sleep(15)                                      # the network check
        vm.screenshot("2-network")
        vm.key("ret")
        time.sleep(5)
        vm.screenshot("3-disk")
        vm.key("ret")
        time.sleep(2)
        vm.type("tester\t")                                # user name
        vm.key("ctrl", "a"); vm.type("testbox\t")          # computer name
        vm.type(PASSWORD + "\t" + PASSWORD + "\t")         # password, twice
        vm.type("\t\t")                                    # time zone and the encryption switch, as they are
        vm.type(PASSPHRASE + "\t" + PASSPHRASE)            # disk passphrase, twice
        time.sleep(1)
        vm.screenshot("4-you")
        vm.key("ret")
        time.sleep(2)
        vm.screenshot("5-summary")
        vm.key("ret")                                       # Install: opens the confirmation
        time.sleep(2)
        vm.screenshot("6-confirm")
        vm.click(851, 490)                                  # the dialog's Install, with the pointer
        time.sleep(30)
        vm.screenshot("7-installing")
        # The install's log, read on the serial console, says when it ends.
        vm.send("until grep -qE \"This install's log|^install.sh: \" /tmp/arch-minimal-install.log 2>/dev/null; do sleep 5; done; tail -2 /tmp/arch-minimal-install.log; echo END-$((6*7))\r")
        print("  " + vm.expect(r"(?s)(.*?)END-42", timeout=3600).group(1).strip()[-300:], flush=True)
        time.sleep(3)
        vm.screenshot("8-done")
        vm.send("echo COW-$((6*7)) $(df -m --output=used /run/archiso/cowspace | tail -1) END\r")
        print(f"  live system's memory used for changes: {vm.expect(r'COW-42 (\d+) END', timeout=60).group(1)} MiB", flush=True)
        vm.send("poweroff\r")
        vm.process.wait(timeout=120)
    finally:
        vm.stop()
    print("gui: installed", flush=True)

    vm = VM("gui-first-boot", ["blank.img"], live=False, screen=True)
    try:
        unlock(vm, "gui-first-boot")
        vm.answer(r"testbox login:", "tester", timeout=300)
        vm.answer(r"Password:", PASSWORD, timeout=60)
        vm.expect(r"\$ ", timeout=60)
        vm.send("echo BOOTED-$((6*7)) $(findmnt -no FSTYPE /) $(systemctl is-active sddm) $(cat /etc/timezone 2>/dev/null; readlink /etc/localtime)\r")
        print("first boot: " + vm.expect(r"BOOTED-42 ([^\r\n]*)", timeout=60).group(1).strip(), flush=True)
        vm.send("sudo -S poweroff\r"); vm.answer(r"password for tester", PASSWORD, timeout=60)
        vm.process.wait(timeout=120)
    finally:
        vm.stop()
    print("gui: logged in")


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
    if sys.argv[1] in ("blank", "replace", "erase"):
        text_install(sys.argv[1])
    else:
        {"install": install, "refuse": refuse, "gui": gui}[sys.argv[1]]()
