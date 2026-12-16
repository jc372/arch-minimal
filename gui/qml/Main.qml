import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

// The installer window: the steps on the left, one page at a time on the right. Keyboard: Tab between fields,
// Enter goes on, Esc goes back. Everything it does on the disk is install.sh's, the same script the text installer runs.
ApplicationWindow {
    id: window
    width: 1280
    height: 800
    visible: true
    visibility: ["linuxfb", "eglfs"].includes(Qt.platform.pluginName) ? Window.FullScreen : Window.Windowed
    title: "Install bootaarch"
    color: theme.background

    Material.theme: Material.Dark
    Material.accent: theme.accent

    QtObject {
        id: theme
        readonly property color background: "#0e1014"
        readonly property color sidebar: "#14171d"
        readonly property color surface: "#1a1e26"
        readonly property color line: "#2a303b"
        readonly property color text: "#e7e9ee"
        readonly property color dim: "#9aa3b2"
        readonly property color accent: "#b5592a"      // copper: white text on it 4.7:1, on the background 4:1
        readonly property color good: "#4cc38a"
        readonly property color warn: "#e0b341"
        readonly property color bad: "#ef5b5b"
        readonly property real big: 26
        readonly property real normal: 12.5
    }
    property alias theme: theme

    // The answers, filled in by the pages.
    property string disk: ""
    property string mode: ""              // free, blank, pick:<partition>+<partition>... or erase: install.sh's ways
    property string deleteText: ""        // DELETE, typed to install over partitions or erase
    property string eraseName: ""         // the disk's name, typed to erase
    property bool deleteWorking: false    // ticked to delete a working install (one the firmware starts)
    // The ticked partitions that belong to a working install: a firmware boot entry starts them.
    function pickedWorking() { return picked().filter(p => p.booted) }
    readonly property bool deleting: mode === "erase" || mode.startsWith("pick")
    // Whether the chosen disk offers the chosen way (pick, whichever partitions are ticked).
    function wayOffered(d) {
        return !!d && (d.ways.includes(mode) || (mode.startsWith("pick") && d.ways.includes("pick")))
    }
    // The partitions ticked to install over (mode pick:<a>+<b>), as install.sh described them, in disk order.
    function picked() {
        const d = chosenDisk()
        if (!d || !mode.startsWith("pick:")) return []
        const names = mode.slice(5).split("+")
        return d.pickList.filter(p => names.includes(p.node))
    }
    // The space an install over them gets: theirs, with the unallocated space next to them.
    function pickedGib() {
        const ps = picked()
        return ps.length ? Math.floor((ps[ps.length - 1].hi - ps[0].lo) / 1073741824) : 0
    }
    // Why the ticked partitions can't be installed over, or "". install.sh checks the same (pick_region).
    function pickProblem() {
        const d = chosenDisk()
        const ps = picked()
        if (!d || ps.length === 0) return "Tick the partitions to install over"
        if (ps.some(p => p.status !== "ok")) return "A ticked partition can't be installed over"
        const names = ps.map(p => p.node)
        const half = ps.find(p => p.partner && !names.includes(p.partner))
        if (half) return half.node + " and " + half.partner + " are one install (an EFI partition and the system it starts): tick both or neither"
        const nodes = d.pickList.map(p => p.node)
        const first = nodes.indexOf(ps[0].node), last = nodes.indexOf(ps[ps.length - 1].node)
        if (last - first + 1 !== ps.length) return "The ticked partitions must lie side by side: tick the ones between them too"
        if (pickedGib() < 32) return "They give " + pickedGib() + " GiB: 32 GiB are needed"
        return ""
    }
    // A partition in words: "Ubuntu 24.04 LTS (nvme0n1p6, ext4, 120G)", "“ARCH_EFI” (nvme0n1p17, vfat, 2G)".
    function partWords(p) {
        if (!p) return ""
        const what = p.os || (p.partlabel ? "“" + p.partlabel + "”" : p.label ? "“" + p.label + "”"
                                : p.kind === "efi" ? "an EFI partition" : "a Linux partition")
        return what + " (" + p.node + (p.fs ? ", " + p.fs : "") + ", " + p.size + ")"
    }
    function pickedWords() { return picked().map(partWords).join(", ") }
    property bool encrypt: true
    property string passphrase: ""
    property string hostname: "arch"
    property string user: ""
    property string password: ""
    property string timezone: backend.timezone
    property string channel: "stable"
    property string armSource: "snapshot"

    readonly property var pages: [
        {name: "welcome", title: "Welcome"}, {name: "network", title: "Network"}, {name: "disk", title: "Disk"},
        {name: "you", title: "You"}, {name: "summary", title: "Summary"}, {name: "install", title: "Install"}]
    property int page: 0
    readonly property int pageCount: pages.length
    readonly property string pageName: pages[page].name
    readonly property var current: stack.children[page]
    readonly property bool installing: backend.state !== "idle"
    onPageChanged: current.shown()

    function chosenDisk() {
        for (const d of backend.disks) if (d.name === disk) return d
        return null
    }
    function next() {
        if (installing || !current.canNext) return
        if (current.confirmFirst) { confirm.open(); return }
        if (page < pageCount - 1) page++
    }
    function back() { if (!installing && page > 0) page-- }
    function start() {
        const answers = {CHANNEL: channel, ARM_SOURCE: armSource, DISK_NAME: disk, MODE: mode, ENCRYPT: encrypt ? "yes" : "no",
                         NEW_HOSTNAME: hostname, NEW_USER: user, TIMEZONE: timezone}
        if (deleting) answers.DELETE = deleteText
        if (pickedWorking().length && deleteWorking) answers.DELETE_WORKING = "WORKING"
        if (mode === "erase") answers.ERASE_NAME = eraseName
        backend.install(answers,
                        encrypt ? passphrase : "", password)
        confirm.close()
        page = pageCount - 1
    }

    Shortcut { sequences: ["Return", "Enter"]; enabled: !confirm.opened; onActivated: window.next() }
    Shortcut { sequence: "Escape"; enabled: !confirm.opened; onActivated: window.back() }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        // The steps, Proxmox-style.
        Rectangle {
            Layout.fillHeight: true
            Layout.preferredWidth: 260
            color: theme.sidebar
            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 28
                spacing: 6
                Label {
                    text: "bootaarch"
                    font.pointSize: theme.big * 0.8
                    font.weight: Font.DemiBold
                    color: theme.text
                }
                Label { text: "based on Arch Linux ARM"; color: theme.dim; Layout.bottomMargin: 28 }
                Repeater {
                    model: window.pages
                    delegate: RowLayout {
                        required property var modelData
                        required property int index
                        spacing: 12
                        Layout.fillWidth: true
                        Rectangle {
                            width: 26; height: 26; radius: 13
                            color: index < window.page ? theme.accent : "transparent"
                            border.color: index <= window.page ? theme.accent : theme.line
                            border.width: 2
                            Label {
                                anchors.centerIn: parent
                                text: index < window.page ? "✓" : index + 1
                                color: index < window.page ? "white" : index === window.page ? theme.accent : theme.dim
                                font.weight: Font.DemiBold
                            }
                        }
                        Label {
                            text: modelData.title
                            color: index === window.page ? theme.text : theme.dim
                            font.weight: index === window.page ? Font.DemiBold : Font.Normal
                            font.pointSize: theme.normal
                            Layout.fillWidth: true
                            Layout.preferredHeight: 38
                            verticalAlignment: Text.AlignVCenter
                        }
                    }
                }
                Item { Layout.fillHeight: true }
                Label {
                    visible: backend.dryRun
                    text: "DRY RUN: nothing is changed"
                    color: theme.warn
                    font.weight: Font.DemiBold
                }
                Label {
                    text: backend.machine || "This computer"
                    color: theme.dim
                    wrapMode: Text.Wrap
                    Layout.fillWidth: true
                }
                Label {
                    text: "installer built " + Qt.application.version
                    color: theme.dim
                    opacity: 0.6
                    font.pointSize: theme.normal * 0.8
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0
            StackLayout {
                id: stack
                currentIndex: window.page
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.margins: 48
                Layout.bottomMargin: 16
                WelcomePage {}
                NetworkPage {}
                DiskPage {}
                AboutYouPage {}
                SummaryPage {}
                InstallPage {}
            }
            // Back and next.
            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 76
                color: theme.background
                visible: !window.installing
                Rectangle { width: parent.width; height: 1; color: theme.line }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 48
                    anchors.rightMargin: 48
                    spacing: 12
                    Btn {
                        text: "Text installer"
                        visible: window.page === 0
                        onClicked: backend.textInstaller()
                    }
                    Btn {
                        text: "Power off"
                        visible: window.page === 0
                        onClicked: backend.powerOff()
                    }
                    Item { Layout.fillWidth: true }
                    Label {
                        text: window.current.hint || ""
                        color: theme.dim
                        visible: !window.current.canNext
                    }
                    Btn {
                        text: "Back"
                        visible: window.page > 0
                        onClicked: window.back()
                    }
                    Btn {
                        text: window.current.nextText || "Next"
                        primary: true
                        danger: window.deleting && window.pageName === "summary"
                        enabled: window.current.canNext
                        onClicked: window.next()
                    }
                }
            }
        }
    }

    Dialog {
        id: confirm
        anchors.centerIn: parent
        modal: true
        width: 560
        padding: 28
        topPadding: 8
        // Drawn here: the style's own popups use effects the software renderer can't draw.
        background: Rectangle { color: theme.surface; radius: 14; border.color: theme.line }
        Overlay.modal: Rectangle { color: "#c0000000" }
        header: Label {
            text: window.mode === "erase" ? "Erase " + window.disk + " and install?"
                : window.mode.startsWith("pick") ? "Delete " + window.picked().map(p => p.node).join(", ") + " and install?"
                : "Install on " + window.disk + "?"
            color: window.deleting ? theme.bad : theme.text
            font.pointSize: theme.normal * 1.5
            font.weight: Font.DemiBold
            wrapMode: Text.Wrap             // a long system name ("Ubuntu Stonking Stingray (development branch)")
            padding: 28
            bottomPadding: 4
        }
        Label {
            width: parent.width
            wrapMode: Text.Wrap
            color: theme.text
            text: {
                const what = window.mode === "blank" ? "It gets a new partition table, then two partitions."
                    : window.mode === "erase" ? "Last chance. Every partition on " + window.disk + " is deleted, with everything in it" + (window.chosenDisk() && window.chosenDisk().windows ? ", Windows included" : "") + ", and it gets a new partition table. There is no undo."
                    : window.mode.startsWith("pick") ? "Last chance. " + window.pickedWords() + (window.picked().length > 1 ? " are" : " is") + " deleted, with everything in " + (window.picked().length > 1 ? "them" : "it") + ". Every other partition stays exactly as it is. There is no undo."
                    : "Two partitions are added in its unallocated space. Every partition already on it stays exactly as it is."
                return what + (backend.dryRun ? "\n\nDry run: nothing is changed." : "")
            }
        }
        footer: DialogButtonBox {
            padding: 20
            spacing: 10
            background: Item {}
            Btn { text: "Cancel"; DialogButtonBox.buttonRole: DialogButtonBox.RejectRole }
            Btn {
                text: window.deleting ? "Delete and install" : "Install"
                primary: true
                danger: window.deleting
                DialogButtonBox.buttonRole: DialogButtonBox.AcceptRole
            }
        }
        onAccepted: window.start()
    }

    IdleScreen { anchors.fill: parent; z: 100 }
}
