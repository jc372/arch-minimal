import QtQuick
import QtQuick.Controls

// A picture of a disk: its partitions to scale. mode (free, blank, replace, linux:<partition>, erase) says what the install does:
// without showNew, what it deletes is red; with showNew, the two new partitions are blue, where they'll go.
Item {
    id: bar
    property var disk
    property string mode: "free"
    property bool showNew: false
    implicitHeight: 34

    readonly property real minGap: 32 * 1024 * 1024 * 1024
    readonly property var segments: {
        if (!disk) return []
        const total = disk.bytes
        const parts = (disk.partitions || []).slice().sort((a, b) => a.start - b.start)
        const out = []
        let at = 1024 * 1024
        let best = -1
        const gap = (from, to) => {
            if (to - from < 64 * 1024 * 1024) return
            out.push({kind: "free", start: from, size: to - from})
            if (to - from >= bar.minGap && (best < 0 || to - from > out[best].size)) best = out.length - 1
        }
        const linuxNode = mode.startsWith("linux:") ? "/dev/" + mode.slice(6) : ""
        const deleted = p => mode === "erase" || (mode === "replace" && (p.name === "ARCH_EFI" || p.name === "ARCH_ROOT"))
                          || p.node === linuxNode
        if (mode === "erase" && showNew) {
            return [{kind: "new-efi", start: 0, size: 2 * 1073741824, name: "ARCH_EFI"},
                    {kind: "new-root", start: 2 * 1073741824, size: total - 2 * 1073741824, name: "ARCH_ROOT"}]
        }
        for (const p of parts) {
            gap(at, p.start)
            if (linuxNode && showNew && deleted(p)) {
                const efi = 2 * 1024 * 1024 * 1024
                out.push({kind: "new-efi", start: p.start, size: efi, name: "ARCH_EFI"},
                         {kind: "new-root", start: p.start + efi, size: p.size - efi, name: "ARCH_ROOT"})
            } else if (mode === "replace" && showNew && deleted(p)) {
                out.push({kind: p.name === "ARCH_EFI" ? "new-efi" : "new-root", start: p.start, size: p.size, name: p.name})
            } else {
                out.push({kind: deleted(p) ? "delete" : "part", start: p.start, size: p.size, name: p.name, type: p.type})
            }
            at = p.start + p.size
        }
        gap(at, total)
        if (mode === "replace" || linuxNode) return out
        if (showNew && best >= 0) {
            const free = out[best]
            const efi = 2 * 1024 * 1024 * 1024
            out.splice(best, 1, {kind: "new-efi", start: free.start, size: efi, name: "ARCH_EFI"},
                       {kind: "new-root", start: free.start + efi, size: free.size - efi, name: "ARCH_ROOT"})
        }
        return out
    }

    Rectangle { anchors.fill: parent; radius: 6; color: theme.background; border.color: theme.line }
    Row {
        anchors.fill: parent
        anchors.margins: 2
        spacing: 1
        clip: true
        Repeater {
            model: bar.segments
            delegate: Rectangle {
                required property var modelData
                readonly property real share: bar.disk ? modelData.size / bar.disk.bytes : 0
                width: Math.max(3, share * (bar.width - 4))
                height: parent.height
                radius: 4
                color: modelData.kind === "delete" ? theme.bad
                     : modelData.kind === "new-root" ? theme.accent
                     : modelData.kind === "new-efi" ? Qt.darker(theme.accent, 1.6)
                     : modelData.kind === "free" ? "transparent"
                     : /ntfs|basic data|EBD0A0A2/i.test(modelData.type + modelData.name) ? "#3b4a63" : "#353b47"
                border.color: modelData.kind === "free" ? theme.line : "transparent"
                Label {
                    anchors.centerIn: parent
                    width: parent.width - 8
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    visible: parent.width > 60
                    color: modelData.kind === "free" ? theme.dim : "white"
                    font.pointSize: theme.normal * 0.85
                    text: (modelData.kind === "free" ? "unallocated" : modelData.name || "")
                          + "  " + Math.round(modelData.size / 1073741824) + " GiB"
                }
            }
        }
    }
}
