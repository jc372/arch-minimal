import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

// One page of the installer: a title, a line under it, then the page's own content.
ColumnLayout {
    id: page
    property string title
    property string subtitle
    property bool canNext: true
    property string nextText: "Next"
    property string hint: ""
    property bool confirmFirst: false
    signal shown()                       // the page came into view: it puts the keyboard focus where typing starts
    default property alias content: body.data
    spacing: 8

    Label {
        text: page.title
        font.pointSize: theme.big
        font.weight: Font.DemiBold
        color: theme.text
    }
    Label {
        text: page.subtitle
        visible: text !== ""
        color: theme.dim
        wrapMode: Text.Wrap
        Layout.fillWidth: true
        Layout.bottomMargin: 20
    }
    ColumnLayout {
        id: body
        spacing: 14
        Layout.fillWidth: true
        Layout.fillHeight: true
    }
}
