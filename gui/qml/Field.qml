import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// A labelled text field with a line under it for a problem.
ColumnLayout {
    id: field
    property alias label: caption.text
    property alias text: input.text
    property alias placeholder: input.placeholderText
    property bool secret: false
    property string problem: ""
    property alias input: input
    spacing: 2
    Label { id: caption; color: theme.dim }
    RowLayout {
        spacing: 8
        Layout.fillWidth: true
        TextField {
            id: input
            Layout.fillWidth: true
            echoMode: field.secret && !reveal.checked ? TextInput.Password : TextInput.Normal
            inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
        }
        // A secret can be shown, to check what was typed (no one else reads this screen during an install).
        Btn {
            id: reveal
            visible: field.secret
            checkable: true
            focusPolicy: Qt.NoFocus
            text: checked ? "Hide" : "Show"
            Layout.alignment: Qt.AlignVCenter
        }
    }
    Label {
        text: field.problem
        color: theme.warn
        visible: text !== "" && input.text !== ""
        font.pointSize: theme.normal * 0.9
    }
}
