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
            : "This takes a while: most of it is downloading packages. You can watch every command under Details."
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
        visible: !details.checked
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

    ScrollView {
        id: logView
        visible: details.checked
        Layout.fillWidth: true
        Layout.fillHeight: true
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
    Item { Layout.fillHeight: true; visible: !details.checked }

    RowLayout {
        spacing: 12
        Btn { id: details; text: checked ? "Hide details" : "Details"; checkable: true }
        Item { Layout.fillWidth: true }
        Btn {
            text: "Start over"
            visible: backend.state === "failed"
            onClicked: { backend.reset(); backend.loadDisks(); window.page = 0 }
        }
        Btn { text: "Power off"; visible: backend.state !== "running"; onClicked: backend.powerOff() }
        Btn {
            text: "Restart"
            primary: true
            visible: backend.state === "done"
            focus: visible
            onClicked: backend.reboot()
        }
    }
    Label {
        visible: backend.state === "failed"
        text: "The full log is in /tmp/arch-minimal-install.log. Start over goes back to the first page, which also offers the text installer."
        color: theme.dim
        wrapMode: Text.Wrap
        Layout.fillWidth: true
    }
}
