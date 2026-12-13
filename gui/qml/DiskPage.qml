import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// Where to install, and how. Into unallocated space or a blank disk nothing is deleted. Replacing a previous install,
// installing over a Linux partition (another distribution's) or erasing a whole disk deletes data: those open a red box saying exactly what goes, and DELETE must be typed
// (and, to erase, the disk's name). install.sh decides which disks allow which (scan_disks), never this page.
Step {
    id: diskPage
    title: "Where to install"
    subtitle: "Normally into unallocated space, space no partition uses: every partition already there stays exactly as it is. It needs 32 GiB."

    readonly property var disk: window.chosenDisk()
    readonly property bool deleting: window.deleting
    readonly property bool confirmed: !deleting || (window.deleteText === "DELETE"
        && (window.mode !== "erase" || window.eraseName === window.disk))
    canNext: disk !== null && disk.ways.includes(window.mode) && confirmed
    hint: backend.disksLoading ? "Looking at the disks…"
        : !disk ? "Pick a disk"
        : window.mode === "" ? "Pick how to install on " + disk.name
        : !confirmed ? (window.deleteText !== "DELETE" ? "Type DELETE to confirm" : "Type the disk's name to confirm") : ""

    readonly property var usable: backend.disks.filter(d => d.ways.length > 0)
    onShown: list.forceActiveFocus()
    // A disk's safest way, picked when the disk is: never one that deletes. Those are chosen by the person only.
    function safest(d) { return d.ways.find(w => w === "free" || w === "blank") || "" }
    function choose(d, way) {
        if (window.disk !== d.name || window.mode !== way) { window.deleteText = ""; window.eraseName = "" }
        window.disk = d.name
        window.mode = way
    }
    Connections {
        target: backend
        function onDisksChanged() {
            const d = window.chosenDisk()
            if (!d && diskPage.usable.length) diskPage.choose(diskPage.usable[0], diskPage.safest(diskPage.usable[0]))
            // The disk changed (a failed install rolled back, say): a way it no longer offers can't stay chosen.
            else if (d && window.mode !== "" && !d.ways.includes(window.mode)) diskPage.choose(d, diskPage.safest(d))
        }
    }

    ListView {
        id: list
        Layout.fillWidth: true
        Layout.fillHeight: true
        clip: true
        spacing: 10
        model: backend.disks
        focus: true
        keyNavigationEnabled: true
        // The arrow keys pick a disk, as a click does, with its safest way.
        onCurrentIndexChanged: {
            if (!activeFocus) return                // only the keyboard; not the list loading or reloading
            const d = backend.disks[currentIndex]
            if (d && d.ways.length && window.disk !== d.name) diskPage.choose(d, diskPage.safest(d))
        }
        delegate: ItemDelegate {
            id: card
            required property var modelData
            required property int index
            readonly property bool usable: modelData.ways.length > 0
            readonly property bool chosen: window.disk === modelData.name
            width: ListView.view.width
            enabled: usable
            onClicked: { list.currentIndex = index; if (!chosen) diskPage.choose(modelData, diskPage.safest(modelData)) }
            background: Rectangle {
                radius: 10
                color: theme.surface
                border.width: card.chosen ? 2 : 1
                border.color: card.chosen ? (diskPage.deleting ? theme.bad : theme.accent) : card.visualFocus ? theme.dim : theme.line
                opacity: card.usable ? 1 : 0.55
            }
            contentItem: ColumnLayout {
                spacing: 10
                RowLayout {
                    Label { text: card.modelData.model || card.modelData.name; color: theme.text; font.weight: Font.DemiBold; font.pointSize: theme.normal * 1.1 }
                    Label { text: card.modelData.name + " · " + card.modelData.size; color: theme.dim }
                    Item { Layout.fillWidth: true }
                    Label {
                        text: ({free: card.modelData.freeGib + " GiB free", blank: "blank disk", small: "no free space",
                                table: "not a GPT disk", mounted: "in use"})[card.modelData.verdict] || card.modelData.verdict
                        color: card.modelData.ways.includes("free") || card.modelData.ways.includes("blank") ? theme.good : theme.dim
                    }
                }
                DiskBar {
                    disk: card.modelData
                    mode: card.chosen ? window.mode : ""
                    showNew: card.chosen && !diskPage.deleting
                    Layout.fillWidth: true
                }

                // How: shown when there's more than one way, or the only way deletes something.
                ColumnLayout {
                    visible: card.chosen && (card.modelData.ways.length > 1 || diskPage.safest(card.modelData) === "")
                    Layout.fillWidth: true
                    spacing: 0
                    Repeater {
                        model: card.modelData.ways
                        delegate: RadioButton {
                            required property string modelData
                            Layout.fillWidth: true          // so a long line wraps inside the card, and the button grows
                            checked: window.mode === modelData
                            onToggled: diskPage.choose(card.modelData, modelData)
                            readonly property var part: modelData.startsWith("linux:") ? card.modelData.linux[modelData.slice(6)] : null
                            text: part ? "Install over " + window.partWords(part) + ", " + part.gib + " GiB: deletes it"
                                : ({free: "Install next to what's there, in the " + card.modelData.freeGib + " GiB of unallocated space",
                                    blank: "Install on the blank disk",
                                    replace: "Replace the previous Arch Linux install (" + card.modelData.replaceGib + " GiB): deletes it",
                                    erase: "Erase the whole disk (" + card.modelData.eraseGib + " GiB): deletes everything on it"
                                           + (card.modelData.windows ? ", Windows included" : "")})[modelData]
                            contentItem: Label {
                                leftPadding: parent.indicator.width + parent.spacing
                                text: parent.text
                                color: modelData === "free" || modelData === "blank" ? theme.text : theme.bad
                                wrapMode: Text.Wrap
                                verticalAlignment: Text.AlignVCenter
                            }
                        }
                    }
                }

                // The big warning, and DELETE typed. A Control, so its height always follows its content, however
                // many lines the text wraps to.
                Control {
                    visible: card.chosen && diskPage.deleting
                    Layout.fillWidth: true
                    padding: 16
                    background: Rectangle {
                        radius: 8
                        color: Qt.rgba(0.94, 0.36, 0.36, 0.12)
                        border.color: theme.bad
                        border.width: 2
                    }
                    contentItem: ColumnLayout {
                        id: warning
                        spacing: 8
                        Label {
                            text: "⚠  This deletes data. There is no undo."
                            color: theme.bad
                            font.weight: Font.Bold
                            font.pointSize: theme.normal * 1.15
                        }
                        Label {
                            Layout.fillWidth: true
                            wrapMode: Text.Wrap
                            color: theme.text
                            text: window.mode === "replace"
                                ? "The previous Arch Linux install on " + card.modelData.name + " (its ARCH_EFI and ARCH_ROOT partitions, the red part of the picture) is deleted, with everything in it: that system, its users' files, its settings. Every other partition on this disk stays exactly as it is."
                                : window.linuxPart()
                                ? window.partWords(window.linuxPart()) + ", the red part of the picture, is deleted, with everything in it" + (window.linuxPart().os ? ": that system, its users' files, its settings. Its firmware boot entries are removed; its files in the EFI partition stay, unused" : "") + ". Every other partition on this disk stays exactly as it is."
                                : "Every partition on " + card.modelData.name + " (" + (card.modelData.model || card.modelData.size) + ") is deleted, with everything in it."
                                  + (card.modelData.windows ? " WINDOWS IS DELETED TOO, with its recovery partition (" + card.modelData.windows + "): only the laptop maker's recovery media puts it back." : "")
                                  + " A disk holding a laptop's firmware partitions is never erased."
                        }
                        Label {
                            text: "Copy anything you want to keep somewhere else first."
                            color: theme.text
                        }
                        RowLayout {
                            spacing: 16
                            Field {
                                label: "Type DELETE"
                                Layout.preferredWidth: 220
                                text: window.deleteText
                                onTextChanged: window.deleteText = text
                            }
                            Field {
                                visible: window.mode === "erase"
                                label: "Type the disk's name: " + card.modelData.name
                                Layout.preferredWidth: 280
                                text: window.eraseName
                                onTextChanged: window.eraseName = text
                            }
                        }
                    }
                }

                Label {
                    visible: !card.usable || (card.chosen && card.modelData.eraseNote !== "")
                    text: !card.usable ? card.modelData.note : "Never erased: " + card.modelData.eraseNote
                    color: theme.dim
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                    font.pointSize: theme.normal * 0.9
                }
            }
        }
    }
    Label {
        visible: !backend.disksLoading && diskPage.usable.length === 0
        text: "No disk has 32 GiB of unallocated space. Make room in Windows first: Disk Management, right-click its partition, Shrink Volume. Then restart this installer."
        color: theme.warn
        wrapMode: Text.Wrap
        Layout.fillWidth: true
    }
    RowLayout {
        Label {
            text: "In the picture: blue is new, red is deleted, grey stays as it is."
            color: theme.dim
            Layout.fillWidth: true
        }
        Btn { text: "Look again"; onClicked: backend.loadDisks() }
    }
}
