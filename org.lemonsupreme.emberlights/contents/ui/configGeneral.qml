import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    property alias cfg_roomName: roomField.text
    property alias cfg_title: titleField.text
    property alias cfg_pollSeconds: pollSpin.value
    property alias cfg_showScenes: scenesCheck.checked

    Kirigami.FormLayout {
        QQC2.TextField {
            id: roomField
            Kirigami.FormData.label: "Hue-Raum:"
            Layout.fillWidth: true
            placeholderText: "Bedroom"
        }
        QQC2.Label {
            text: "Name des Raums wie in der Hue-App. Leer lassen, um alle Lampen zu zeigen."
            font: Kirigami.Theme.smallFont
            opacity: 0.7
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
        QQC2.TextField {
            id: titleField
            Kirigami.FormData.label: "Überschrift:"
            Layout.fillWidth: true
        }
        QQC2.SpinBox {
            id: pollSpin
            Kirigami.FormData.label: "Status abfragen alle:"
            from: 2; to: 300
            textFromValue: (v) => v + " s"
            valueFromText: (t) => parseInt(t)
        }
        QQC2.CheckBox {
            id: scenesCheck
            Kirigami.FormData.label: "Szenen:"
            text: "Szenen des Raums als Knöpfe anzeigen"
        }
    }
}
