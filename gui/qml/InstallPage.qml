import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

Step {
    id: installPage
    title: backend.state === "done" ? "Arch Linux is installed"
         : backend.state === "failed" ? "The install stopped" : "Installing"
    subtitle: backend.state === "done" ? "Take out the USB stick (or the ISO, in a virtual machine), then restart. Pick \"Limine\" in the firmware's boot menu if it doesn't start by itself."
            : backend.state === "failed" ? backend.failure
            : "This takes a while: most of it is downloading packages. Below is every command it runs, and its output."
    canNext: false

    readonly property var steps: [
        [2, "Checks"], [3, "Package sources"], [4, "Your laptop"], [5, "The disk"], [6, "The plan"],
        [7, "Partitions"], [8, "Boot settings"], [9, "Packages"], [10, "Settings"], [11, "Boot loader"]]

    // Busy, not a percentage: how long each step takes depends on the network and the disk, so a percentage would
    // only guess. The steps below and the package count say where it is.
    ProgressBar {
        Layout.fillWidth: true
        Layout.maximumWidth: 900
        indeterminate: backend.state === "running"
        value: backend.state === "done" ? 1 : 0
    }
    RowLayout {
        Layout.maximumWidth: 900
        Label {
            text: backend.state === "running" ? backend.step : ""
            color: theme.text
            font.weight: Font.DemiBold
        }
        Item { Layout.fillWidth: true }
        Label { text: backend.count; color: theme.dim; visible: backend.state === "running" && text !== "" }
    }
    Label {
        text: backend.state === "running" ? backend.detail : ""
        color: theme.dim
        elide: Text.ElideRight
        Layout.fillWidth: true
        Layout.maximumWidth: 900
        font.family: "monospace"
        font.pointSize: theme.normal * 0.85
    }

    Flow {
        Layout.fillWidth: true
        Layout.maximumWidth: 900
        Layout.topMargin: 8
        spacing: 8
        Repeater {
            model: installPage.steps
            delegate: Rectangle {
                required property var modelData
                readonly property bool done: backend.state === "done" || backend.stepNumber > modelData[0]
                readonly property bool now: backend.stepNumber === modelData[0] && backend.state === "running"
                readonly property bool broke: backend.stepNumber === modelData[0] && backend.state === "failed"
                width: chip.implicitWidth + 28
                height: 32
                radius: 16
                color: done ? Qt.rgba(0.30, 0.76, 0.54, 0.15) : now ? Qt.rgba(0.09, 0.58, 0.82, 0.2)
                     : broke ? Qt.rgba(0.94, 0.36, 0.36, 0.2) : "transparent"
                border.color: done ? theme.good : now ? theme.accent : broke ? theme.bad : theme.line
                Label {
                    id: chip
                    anchors.centerIn: parent
                    text: (parent.done ? "✓ " : parent.broke ? "✕ " : "") + modelData[1]
                    color: parent.done || parent.now || parent.broke ? theme.text : theme.dim
                }
            }
        }
    }

    // The log, always open: what the installer is doing, every command and its output, and the error if it stops.
    ScrollView {
        id: logView
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.topMargin: 4
        TextArea {
            id: logText
            readOnly: true
            text: backend.log
            font.family: "monospace"
            font.pointSize: theme.normal * 0.8
            color: theme.dim
            wrapMode: Text.WrapAnywhere
            background: Rectangle { color: theme.surface; radius: 8 }
            onTextChanged: cursorPosition = length
        }
    }

    // After a failure: restart and run the installer again. What this run added was removed (rollback); the disk
    // page then shows the disk as it is now.
    Label {
        visible: backend.state === "failed"
        // install.sh's rollback says so in the log; a failure before step 7 changed nothing on the disk.
        text: "Restart the laptop with the USB stick still in, and run the installer again. "
              + (backend.log.includes("Removing only the partitions this run added")
                 ? "The partitions this run added were removed again (the log says how that went). "
                 : backend.log.includes("sfdisk --append") ? "Check the disk page when it starts: it shows what is on the disk now. "
                 : "Nothing on the disk was changed. ")
              + "The full log is in /tmp/arch-minimal-install.log until then."
        color: theme.text
        wrapMode: Text.Wrap
        Layout.fillWidth: true
    }
    RowLayout {
        spacing: 12
        Item { Layout.fillWidth: true }
        Btn { text: "Power off"; visible: backend.state !== "running"; onClicked: backend.powerOff() }
        Btn {
            text: "Restart"
            primary: true
            visible: backend.state === "done" || backend.state === "failed"
            focus: visible
            onClicked: backend.reboot()
        }
    }
}
