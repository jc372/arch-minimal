import QtQuick
import QtQuick.Controls

// A picture of a disk: its partitions to scale. mode (free, blank, pick:<partition>+..., erase) says what the install does:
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
        // The ticked partitions (mode pick:<a>+<b>): sfdisk calls them /dev/<name>.
        const pickedNodes = mode.startsWith("pick:") ? mode.slice(5).split("+").map(n => "/dev/" + n) : []
        const deleted = p => mode === "erase" || pickedNodes.includes(p.node)
        if (mode === "erase" && showNew) {
            return [{kind: "new-efi", start: 0, size: 2 * 1073741824, name: "BOOTAARCH_EFI"},
                    {kind: "new-root", start: 2 * 1073741824, size: total - 2 * 1073741824, name: "BOOTAARCH_ROOT"}]
        }
        for (const p of parts) {
            gap(at, p.start)
            out.push({kind: deleted(p) ? "delete" : "part", start: p.start, size: p.size, name: p.name, type: p.type})
            at = p.start + p.size
        }
        gap(at, total)
        if (mode.startsWith("pick")) {
            // After: the new partitions fill the ticked ones' space, with the unallocated space next to them.
            const picks = (disk.pickList || []).filter(p => pickedNodes.includes("/dev/" + p.node))
            if (!showNew || picks.length === 0) return out
            const lo = picks[0].lo, hi = picks[picks.length - 1].hi
            const efi = 2 * 1024 * 1024 * 1024
            return out.filter(s => s.start + s.size <= lo || s.start >= hi)
                      .concat([{kind: "new-efi", start: lo, size: efi, name: "BOOTAARCH_EFI"},
                               {kind: "new-root", start: lo + efi, size: hi - lo - efi, name: "BOOTAARCH_ROOT"}])
                      .sort((a, b) => a.start - b.start)
        }
        if (showNew && best >= 0) {
            const free = out[best]
            const efi = 2 * 1024 * 1024 * 1024
            out.splice(best, 1, {kind: "new-efi", start: free.start, size: efi, name: "BOOTAARCH_EFI"},
                       {kind: "new-root", start: free.start + efi, size: free.size - efi, name: "BOOTAARCH_ROOT"})
        }
        return out
    }

    Rectangle { anchors.fill: parent; radius: 6; color: theme.background; border.color: theme.line }
    // Every segment gets at least minWidth, and the rest of the bar is shared by size, so they always add up to the
    // bar's width. (Each one's width used to be at least 3 px on top of its share: on a Snapdragon disk, with a dozen
    // tiny firmware partitions, the row ran past the end and the partitions there, a previous install's, were cut off.)
    readonly property real minWidth: 4
    readonly property real sized: segments.reduce((sum, s) => sum + s.size, 0)
    readonly property real spare: Math.max(0, width - 4 - (segments.length - 1) - segments.length * minWidth)
    Row {
        anchors.fill: parent
        anchors.margins: 2
        spacing: 1
        clip: true
        Repeater {
            model: bar.segments
            delegate: Rectangle {
                required property var modelData
                width: bar.minWidth + (bar.sized > 0 ? modelData.size / bar.sized * bar.spare : 0)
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
