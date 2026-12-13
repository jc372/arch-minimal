import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Step {
    id: summary
    title: "Ready to install"
    subtitle: "Nothing has changed yet. Check this, then press Install."
    nextText: window.deleting ? "Delete and install" : "Install"
    confirmFirst: true
    readonly property var disk: window.chosenDisk()

    GridLayout {
        columns: 2
        columnSpacing: 28
        rowSpacing: 12
        Layout.maximumWidth: 900
        Repeater {
            model: [
                ["Disk", disk ? (disk.model || disk.name) + " (" + disk.name + ", " + disk.size + ")" : ""],
                ["Deletes", !disk ? "" : window.mode === "erase" ? "EVERYTHING on " + disk.name + ": every partition, with all it holds" + (disk.windows ? ", WINDOWS INCLUDED (" + disk.windows + ")" : "")
                    : window.mode.startsWith("pick") ? window.pickedWords() + ", and all " + (window.picked().length > 1 ? "they hold" : "it holds") + "; and the firmware boot entries that start from them"
                      + (window.pickedWorking().length ? ". THIS IS A WORKING INSTALL: the firmware starts it (" + window.pickedWorking()[0].booted + ")" : "")
                    : "nothing"],
                ["Adds", !disk ? "" : window.mode === "blank" || window.mode === "erase"
                    ? "a new partition table, then a 2 GiB EFI partition and " + ((window.mode === "erase" ? disk.eraseGib : disk.freeGib) - 2) + " GiB for the system"
                    : window.mode.startsWith("pick") ? "a 2 GiB EFI partition and " + (window.pickedGib() - 2) + " GiB for the system, where " + window.picked().map(p => p.node).join(" and ") + (window.picked().length > 1 ? " were" : " was") + " (with the unallocated space next to them)"
                    : "a 2 GiB EFI partition and " + (disk.freeGib - 2) + " GiB for the system, in its unallocated space"],
                ["Encryption", window.encrypt ? "yes: LUKS2, passphrase at every start" : "no"],
                ["User", window.user + " (with sudo)"],
                ["Computer name", window.hostname],
                ["Time zone", window.timezone],
                ["Desktop", "KDE Plasma, lean: Apps & Helpers opens at the first login to add more"],
                ["Packages from", "Arch Linux ARM (" + (window.armSource === "snapshot" ? "Omarchy's tested copy" : "official mirrors")
                    + "), and Omarchy " + window.channel + " for the kernel and laptop support"]
            ]
            delegate: Item {
                required property var modelData
                Layout.columnSpan: 2
                Layout.fillWidth: true
                implicitHeight: row.implicitHeight
                RowLayout {
                    id: row
                    width: parent.width
                    spacing: 28
                    Label { text: modelData[0]; color: theme.dim; Layout.preferredWidth: 140 }
                    Label {
                        text: modelData[1]
                        color: modelData[0] === "Deletes" && window.deleting ? theme.bad : theme.text
                        font.weight: modelData[0] === "Deletes" && window.deleting ? Font.DemiBold : Font.Normal
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
                    }
                }
            }
        }
    }
    Label { text: "Now"; color: theme.dim; Layout.topMargin: 12 }
    DiskBar { disk: summary.disk; mode: window.mode; Layout.fillWidth: true; Layout.maximumWidth: 900 }
    Label { text: "After"; color: theme.dim }
    DiskBar { disk: summary.disk; mode: window.mode; showNew: true; Layout.fillWidth: true; Layout.maximumWidth: 900 }
    Label {
        text: window.mode === "erase" ? "The whole disk is erased first."
            : window.mode.startsWith("pick") ? "Only " + window.picked().map(p => p.node).join(" and ") + (window.picked().length > 1 ? " are" : " is") + " deleted. Every other partition stays exactly as it is: the installer checks that, and if anything fails afterwards it removes only what it added."
            : "Every partition already on the disk stays exactly as it is: the installer checks that afterwards, and if anything fails it removes only what it added."
        color: theme.dim
        wrapMode: Text.Wrap
        Layout.fillWidth: true
        Layout.maximumWidth: 900
    }
    Item { Layout.fillHeight: true }
}
