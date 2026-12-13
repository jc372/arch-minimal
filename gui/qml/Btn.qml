import QtQuick
import QtQuick.Controls

// The installer's button, drawn by itself so it looks the same with any renderer (the live system draws in
// software). primary: the filled one that goes on. A ring shows where the keyboard focus is.
Button {
    id: control
    property bool primary: false
    property bool danger: false          // with primary: red, for the button that deletes data
    readonly property color fill: danger ? theme.bad : theme.accent
    padding: 10
    leftPadding: 20
    rightPadding: 20
    font.weight: primary ? Font.DemiBold : Font.Normal
    contentItem: Label {
        text: control.text
        font: control.font
        color: control.primary ? "white" : theme.text
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        opacity: control.enabled ? 1 : 0.45
    }
    background: Rectangle {
        implicitWidth: 96
        implicitHeight: 40
        radius: 8
        color: control.primary ? (control.down ? Qt.darker(control.fill, 1.25) : control.hovered ? Qt.lighter(control.fill, 1.12) : control.fill)
             : control.down || control.checked ? theme.line : control.hovered ? theme.surface : "transparent"
        opacity: control.enabled ? 1 : 0.35
        border.width: control.visualFocus ? 2 : 0
        border.color: control.primary ? "white" : theme.accent
    }
}
