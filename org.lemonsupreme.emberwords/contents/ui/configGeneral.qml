import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    property alias cfg_filePath: pathField.text
    property alias cfg_interval: intervalSpin.value
    property alias cfg_fadeMs: fadeSpin.value
    property alias cfg_shuffle: shuffleCheck.checked
    property alias cfg_fontSize: sizeSpin.value

    Kirigami.FormLayout {
        QQC2.TextField {
            id: pathField
            Kirigami.FormData.label: "Messages file:"
            Layout.fillWidth: true
            placeholderText: "~/Documents/ember-words.txt"
        }
        QQC2.Label {
            text: "One message per line. Empty lines and lines starting with # are ignored.\nUse \\n inside a line for a line break. The file is re-read before every swap."
            font: Kirigami.Theme.smallFont
            opacity: 0.7
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }
        QQC2.SpinBox {
            id: intervalSpin
            Kirigami.FormData.label: "Show each message for:"
            from: 3; to: 3600; stepSize: 5
            textFromValue: (v) => v + " s"
            valueFromText: (t) => parseInt(t)
        }
        QQC2.SpinBox {
            id: fadeSpin
            Kirigami.FormData.label: "Fade duration:"
            from: 0; to: 10000; stepSize: 100
            textFromValue: (v) => v + " ms"
            valueFromText: (t) => parseInt(t)
        }
        QQC2.CheckBox {
            id: shuffleCheck
            Kirigami.FormData.label: "Order:"
            text: "Random instead of top to bottom"
        }
        QQC2.SpinBox {
            id: sizeSpin
            Kirigami.FormData.label: "Font size:"
            from: 8; to: 120
            textFromValue: (v) => v + " pt"
            valueFromText: (t) => parseInt(t)
        }
    }
}
