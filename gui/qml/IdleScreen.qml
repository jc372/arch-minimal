import QtQuick
import QtQuick.Controls

// After 5 minutes without a key press or pointer movement the screen goes black, so an OLED panel never shows the
// same picture for long. A small line of text moves around it; any key or movement brings the installer back.
Rectangle {
    id: idle
    color: "black"
    visible: backend.idle
    MouseArea { anchors.fill: parent; hoverEnabled: true }
    Label {
        id: line
        color: "#5c6370"
        font.pointSize: theme.normal
        text: backend.state === "running" ? "Installing · " + Math.round(backend.progress * 100) + "%"
            : backend.state === "done" ? "Installed · press a key"
            : backend.state === "failed" ? "The install stopped · press a key" : "Install Arch Linux · press a key"
        x: idle.width / 2; y: idle.height / 2
    }
    Timer {
        interval: 20000
        repeat: true
        running: idle.visible
        triggeredOnStart: true
        onTriggered: {
            line.x = Math.random() * Math.max(0, idle.width - line.width)
            line.y = Math.random() * Math.max(0, idle.height - line.height)
        }
    }
}
