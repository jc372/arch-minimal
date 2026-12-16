import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Full disclosure, before anything else: what gets installed, where each part comes from, and what changes on this
// computer. Keep it in step with install.sh (PACKAGES, DESKTOP, pacman.conf, steps 7, 8 and 11).
Step {
    title: "Install bootaarch"
    subtitle: "A system based on Arch Linux ARM, with a lean KDE Plasma desktop, set up for Snapdragon laptops. Here is everything it does."
    nextText: "Start"

    Flickable {
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentHeight: sections.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        ColumnLayout {
            id: sections
            width: Math.min(parent.width - 16, 900)
            spacing: 14
            Repeater {
                model: [
                    {heading: "What you get", lines: [
                        "Arch Linux ARM: the base system, NetworkManager, sudo, and one user account (root stays locked).",
                        "KDE Plasma, lean: the desktop, its login screen and settings, sound (PipeWire), Bluetooth, a terminal (Konsole), a file manager (Dolphin) and a browser (Chromium). No other apps.",
                        "The Limine boot loader, the btrfs file system, and LUKS2 disk encryption if you choose it.",
                        "Jigs, which opens once at your first login to add apps if you want them. Nothing is added until you pick it there."]},
                    {heading: "Where it comes from", lines: [
                        "Arch Linux ARM's repos (core, extra, alarm): almost everything, from Arch Linux ARM's own mirrors. Omarchy's tested copy of them is an option, for when a newer package doesn't work with its kernel.",
                        "Omarchy's repo (pkgs.omarchy.org), only for what Arch Linux ARM doesn't package: the kernel (linux-omarchy), its device trees and boot stub, Limine's boot-image hook, and on a Snapdragon laptop its firmware and support packages (on X2 chips also the sound profiles). When both repos have a package, Arch Linux ARM's is used.",
                        "pacman checks every package's signature. Nothing is copied from Windows.",
                        "Jigs is the one exception: it comes on this ISO, built from github.com/thinhammer/jigs, not from a signed repo. Its checksum is shown when it goes in. Apps you add with it later name their source (Arch Linux ARM's repos, Flathub, or the maker's installer) and show their commands first."]},
                    {heading: "What changes on this computer", lines: [
                        "Two new partitions in unallocated space: a 2 GiB EFI partition and the system. Existing partitions, Windows' included, are never changed, moved or formatted; on a completely blank disk, a partition table first.",
                        "Only if you choose it, and type DELETE: replacing a previous install made by this installer, installing over one Linux partition (another distribution's, such as Ubuntu's), or erasing a whole disk, Windows included. A disk holding a laptop's firmware partitions is never erased.",
                        "A firmware boot entry named \"Limine\", the boot menu that starts bootaarch, placed last, so whatever starts first today still does.",
                        "One firmware setting (LoaderFeatures), so the boot image never writes to Windows' EFI partition.",
                        "Nothing else. The full log of every command goes into the new system, at /var/log/bootaarch-install.log."]}
                ]
                delegate: ColumnLayout {
                    required property var modelData
                    spacing: 4
                    Layout.fillWidth: true
                    Label {
                        text: modelData.heading
                        color: theme.text
                        font.weight: Font.DemiBold
                        font.pointSize: theme.normal * 1.15
                    }
                    Repeater {
                        model: modelData.lines
                        delegate: RowLayout {
                            required property string modelData
                            spacing: 12
                            Layout.fillWidth: true
                            Rectangle {
                                width: 6; height: 6; radius: 3
                                color: theme.accent
                                Layout.alignment: Qt.AlignTop
                                Layout.topMargin: 8
                            }
                            Label {
                                text: modelData
                                color: theme.dim
                                wrapMode: Text.Wrap
                                Layout.fillWidth: true
                            }
                        }
                    }
                }
            }
            Label {
                text: "Keyboard: Tab moves between fields, Enter goes on, Esc goes back."
                color: theme.dim
                font.pointSize: theme.normal * 0.9
                Layout.topMargin: 4
            }
        }
    }
}
