import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

Step {
    id: networkPage
    title: "Network"
    subtitle: "The packages are downloaded during the install, so it needs the internet. A network cable works by itself."
    canNext: backend.online === "yes"
    hint: backend.online === "checking" ? "Checking the connection…" : "Connect to the internet to go on"
    onShown: list.forceActiveFocus()
    property string selected: ""
    property bool selectedSecure: false

    RowLayout {
        spacing: 12
        Rectangle {
            width: 12; height: 12; radius: 6
            color: backend.online === "yes" ? theme.good : backend.online === "no" ? theme.bad : theme.warn
        }
        Label {
            color: theme.text
            font.pointSize: theme.normal * 1.1
            text: backend.online === "yes" ? "Connected to the internet."
                : backend.online === "no" ? "Not connected." : "Checking the connection…"
        }
        Btn { text: "Check again"; onClicked: backend.checkNetwork() }
    }

    RowLayout {
        Layout.topMargin: 10
        Label { text: "Wi-Fi"; color: theme.text; font.weight: Font.DemiBold; Layout.fillWidth: true }
        Btn { text: "Scan"; onClicked: backend.scanWifi() }
    }
    Label { text: backend.wifiStatus; color: theme.dim; visible: text !== ""; wrapMode: Text.Wrap; Layout.fillWidth: true }

    ListView {
        id: list
        Layout.fillWidth: true
        Layout.maximumWidth: 760
        Layout.fillHeight: true
        clip: true
        spacing: 4
        model: backend.wifi
        focus: true
        keyNavigationEnabled: true
        Keys.onSpacePressed: if (currentItem) currentItem.clicked()
        delegate: ItemDelegate {
            required property var modelData
            required property int index
            width: ListView.view.width
            highlighted: networkPage.selected === modelData.ssid
            onClicked: {
                list.currentIndex = index
                networkPage.selected = modelData.ssid
                networkPage.selectedSecure = modelData.security !== "" && modelData.security !== "--"
                if (networkPage.selectedSecure) wifiPassword.input.forceActiveFocus()
                else backend.connectWifi(modelData.ssid, "")
            }
            contentItem: RowLayout {
                spacing: 14
                Label { text: "▂▄▆█".slice(0, Math.max(1, Math.ceil(modelData.signal / 25))); color: theme.accent; Layout.preferredWidth: 40 }
                Label { text: modelData.ssid; color: theme.text; Layout.fillWidth: true; elide: Text.ElideRight }
                Label { text: modelData.active ? "connected" : (modelData.security && modelData.security !== "--" ? "🔒 " + modelData.security : "open"); color: theme.dim }
            }
        }
    }

    RowLayout {
        visible: networkPage.selected !== "" && networkPage.selectedSecure
        spacing: 12
        Layout.maximumWidth: 760
        Field {
            id: wifiPassword
            label: "Password for " + networkPage.selected
            secret: true
            Layout.fillWidth: true
            input.onAccepted: connect.clicked()
        }
        Btn {
            id: connect
            text: "Connect"
            primary: true
            enabled: wifiPassword.text.length >= 8
            Layout.alignment: Qt.AlignBottom
            onClicked: { backend.connectWifi(networkPage.selected, wifiPassword.text); wifiPassword.text = "" }
        }
    }
}
