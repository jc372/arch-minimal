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
    TextField {
        id: input
        Layout.fillWidth: true
        echoMode: field.secret ? TextInput.Password : TextInput.Normal
        inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
    }
    Label {
        text: field.problem
        color: theme.warn
        visible: text !== "" && input.text !== ""
        font.pointSize: theme.normal * 0.9
    }
}
