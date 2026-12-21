import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: page
    property alias cfg_roomName: roomField.text
    property alias cfg_title: titleField.text
    property alias cfg_pollSeconds: pollSpin.value
    property alias cfg_showScenes: scenesCheck.checked
    property string cfg_language: "en"

    readonly property bool german: cfg_language === "de"
    function tr(en, de) { return german ? de : en }

    Kirigami.FormLayout {
        QQC2.ComboBox {
            id: languageBox
            Kirigami.FormData.label: page.tr("Language:", "Sprache:")
            model: [{ text: "English", value: "en" }, { text: "Deutsch", value: "de" }]
            textRole: "text"
            valueRole: "value"
            Component.onCompleted: currentIndex = Math.max(0, indexOfValue(page.cfg_language))
            onActivated: page.cfg_language = currentValue
        }
        QQC2.TextField {
            id: roomField
            Kirigami.FormData.label: page.tr("Hue room:", "Hue-Raum:")
            Layout.fillWidth: true
            placeholderText: "Bedroom"
        }
        QQC2.Label {
            text: page.tr("Name of the room as in the Hue app. Leave empty to show all lights.",
                          "Name des Raums wie in der Hue-App. Leer lassen, um alle Lampen zu zeigen.")
            font: Kirigami.Theme.smallFont
            opacity: 0.7
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
        QQC2.TextField {
            id: titleField
            Kirigami.FormData.label: page.tr("Heading:", "Überschrift:")
            Layout.fillWidth: true
            placeholderText: page.tr("Lights", "Licht")
        }
        QQC2.SpinBox {
            id: pollSpin
            Kirigami.FormData.label: page.tr("Refresh state every:", "Status abfragen alle:")
            from: 2; to: 300
            textFromValue: (v) => v + " s"
            valueFromText: (t) => parseInt(t)
        }
        QQC2.CheckBox {
            id: scenesCheck
            Kirigami.FormData.label: page.tr("Scenes:", "Szenen:")
            text: page.tr("Show the room's scenes as buttons", "Szenen des Raums als Knöpfe anzeigen")
        }
    }
}
