import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore

PlasmoidItem {
    id: root

    // Colours sampled from the wallpaper's moon
    readonly property color ember: "#D15C40"
    readonly property color ash:   "#AB4C32"

    property date now: new Date()

    preferredRepresentation: fullRepresentation
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground

    Layout.minimumWidth: column.implicitWidth
    Layout.minimumHeight: column.implicitHeight
    Layout.preferredWidth: column.implicitWidth
    Layout.preferredHeight: column.implicitHeight

    Timer {
        interval: 1000; running: true; repeat: true
        onTriggered: root.now = new Date()
    }

    Column {
        id: column
        anchors.left: parent.left
        anchors.top: parent.top
        spacing: 6

        Text {
            text: Qt.formatTime(root.now, "HH:mm")
            color: root.ember
            font.family: "Cinzel"
            font.weight: Font.DemiBold
            font.pointSize: 96
            font.letterSpacing: 4
            renderType: Text.NativeRendering
            anchors.left: parent.left
        }
        Text {
            text: Qt.formatDate(root.now, "dddd, d. MMMM").toUpperCase()
            color: root.ash
            font.family: "Cinzel"
            font.weight: Font.Normal
            font.pointSize: 20
            font.letterSpacing: 6
            anchors.left: parent.left
        }
    }
}
