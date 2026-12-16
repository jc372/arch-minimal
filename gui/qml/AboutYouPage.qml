import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Step {
    id: you
    title: "About you"
    subtitle: "Your account on the new system. Root stays locked: your user gets sudo."

    readonly property string userProblem: user.text === "" ? "required"
        : /^[a-z_][a-z0-9_-]*$/.test(user.text) ? "" : "lower-case letters, digits, - and _"
    readonly property string hostProblem: host.text === "" ? "required"
        : /^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/.test(host.text) ? "" : "letters, digits and -"
    readonly property string passwordProblem: password.text === "" ? "required"
        : password.text !== password2.text ? "the two passwords differ" : ""
    readonly property string passphraseProblem: !window.encrypt ? ""
        : passphrase.text.length < 8 ? "at least 8 characters"
        : passphrase.text !== passphrase2.text ? "the two passphrases differ" : ""
    readonly property bool zoneOk: backend.timezones.includes(zone.editText)
    onShown: user.input.forceActiveFocus()
    canNext: userProblem === "" && hostProblem === "" && passwordProblem === "" && passphraseProblem === "" && zoneOk
    hint: userProblem ? "Your user name: " + userProblem
        : passwordProblem ? "Password: " + passwordProblem
        : passphraseProblem ? "Disk passphrase: " + passphraseProblem
        : hostProblem ? "Computer name: " + hostProblem : !zoneOk ? "Pick a time zone from the list" : ""

    Flickable {
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentHeight: form.implicitHeight
        clip: true
        ColumnLayout {
            id: form
            width: Math.min(parent.width, 760)
            spacing: 14
            GridLayout {
                columns: 2
                columnSpacing: 24
                rowSpacing: 10
                Layout.fillWidth: true
                Field {
                    id: user; label: "Your user name"; placeholder: "e.g. alex"; problem: you.userProblem
                    Layout.fillWidth: true
                    text: window.user; onTextChanged: window.user = text
                }
                Field {
                    id: host; label: "Computer name"; placeholder: "e.g. alex-laptop"; problem: you.hostProblem; Layout.fillWidth: true
                    text: window.hostname; onTextChanged: window.hostname = text
                }
                Field {
                    id: password; label: "Password"; secret: true; Layout.fillWidth: true
                    onTextChanged: window.password = text
                }
                Field {
                    id: password2; label: "Password again"; secret: true; Layout.fillWidth: true
                    problem: password.text !== password2.text ? "the two passwords differ" : ""
                }
                ColumnLayout {
                    spacing: 2
                    Layout.columnSpan: 2
                    Layout.fillWidth: true
                    Label { text: "Time zone"; color: theme.dim }
                    ComboBox {
                        id: zone
                        objectName: "zone"
                        Layout.fillWidth: true
                        popup.background: Rectangle { color: theme.surface; radius: 8; border.color: theme.line }
                        editable: true
                        model: backend.timezones
                        Component.onCompleted: currentIndex = Math.max(0, find(window.timezone))
                        onEditTextChanged: if (backend.timezones.includes(editText)) window.timezone = editText
                        onActivated: window.timezone = currentText
                    }
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: theme.line; Layout.topMargin: 6 }
            RowLayout {
                ColumnLayout {
                    spacing: 2
                    Layout.fillWidth: true
                    Label { text: "Encrypt the disk"; color: theme.text; font.weight: Font.DemiBold }
                    Label {
                        text: "Recommended on a laptop. The passphrase is asked at every start; if nobody types it, the computer turns off after 5 minutes."
                        color: theme.dim; wrapMode: Text.Wrap; Layout.fillWidth: true
                    }
                }
                Switch { checked: window.encrypt; onToggled: window.encrypt = checked }
            }
            GridLayout {
                visible: window.encrypt
                columns: 2
                columnSpacing: 24
                Layout.fillWidth: true
                Field { id: passphrase; label: "Disk passphrase"; secret: true; problem: you.passphraseProblem; Layout.fillWidth: true; onTextChanged: window.passphrase = text }
                Field { id: passphrase2; label: "Passphrase again"; secret: true; Layout.fillWidth: true }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: theme.line; Layout.topMargin: 6 }
            Btn {
                id: more
                text: (checked ? "▾ " : "▸ ") + "Package sources"
                checkable: true
            }
            GridLayout {
                visible: more.checked
                columns: 3
                columnSpacing: 12
                Label { text: "Kernel and laptop support (Omarchy)"; color: theme.dim }
                RadioButton { text: "stable"; checked: window.channel === "stable"; onToggled: window.channel = "stable" }
                RadioButton { text: "release candidate"; checked: window.channel === "rc"; onToggled: window.channel = "rc" }
                Label { text: "Arch Linux ARM"; color: theme.dim }
                RadioButton { text: "official mirrors"; checked: window.armSource === "official"; onToggled: window.armSource = "official" }
                RadioButton { text: "Omarchy's tested copy"; checked: window.armSource === "snapshot"; onToggled: window.armSource = "snapshot" }
            }
        }
    }
}
