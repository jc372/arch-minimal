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
    // Why the check failed, in curl's words (it fetches https://pkgs.omarchy.org/, where the packages come from).
    Label {
        visible: backend.online === "no" && backend.onlineDetail !== ""
        text: "The package server didn't answer: " + backend.onlineDetail
        color: theme.warn; wrapMode: Text.Wrap; Layout.fillWidth: true; Layout.maximumWidth: 760
    }

    RowLayout {
        Layout.topMargin: 10
        Label { text: "Wi-Fi"; color: theme.text; font.weight: Font.DemiBold; Layout.fillWidth: true }
        Btn { text: "Scan"; onClicked: backend.scanWifi() }
    }
    Label { text: backend.wifiStatus; color: theme.dim; visible: text !== ""; wrapMode: Text.Wrap; Layout.fillWidth: true }
    // The access point in use, kept current while this page is open.
    Label { text: backend.wifiLink; color: theme.good; visible: text !== ""; wrapMode: Text.Wrap; Layout.fillWidth: true }
    Timer {
        interval: 3000; repeat: true
        running: networkPage.visible
        onTriggered: backend.scanWifi(false)
    }

    // A failed connect's messages: nmcli's, then the Wi-Fi log during the attempt. Selectable, to copy into a report.
    ScrollView {
        visible: backend.wifiErrors !== ""
        Layout.fillWidth: true
        Layout.maximumWidth: 760
        Layout.preferredHeight: 150
        clip: true
        TextArea {
            text: backend.wifiErrors
            readOnly: true
            selectByMouse: true
            topPadding: 12; bottomPadding: 12; leftPadding: 12; rightPadding: 12
            topInset: 0; bottomInset: 0
            wrapMode: TextEdit.Wrap
            font.family: "DejaVu Sans Mono"
            font.pointSize: theme.normal * 0.8
            color: theme.text
            background: Rectangle { color: theme.surface; radius: 6; border.color: theme.bad; border.width: 1 }
        }
    }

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
                Label { text: "▂▄▆█".slice(0, Math.max(1, Math.ceil(modelData.signal / 25))); color: theme.accent; Layout.preferredWidth: 56 }
                ColumnLayout {
                    spacing: 2
                    Layout.fillWidth: true
                    Label { text: modelData.ssid + "   " + modelData.signal + "%"; color: theme.text; Layout.fillWidth: true; elide: Text.ElideRight }
                    // The strongest access point in each band, and the band a connection made here is locked to.
                    Label {
                        text: modelData.bands + (modelData.uses !== "6 GHz" ? "   →  uses " + modelData.uses : "")
                        color: theme.dim; font.pointSize: theme.normal * 0.85
                        Layout.fillWidth: true; elide: Text.ElideRight
                    }
                }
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
