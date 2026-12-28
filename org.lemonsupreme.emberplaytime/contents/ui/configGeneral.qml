import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: page
    property alias cfg_title: titleField.text
    property alias cfg_showGames: gamesCheck.checked
    property alias cfg_warnPercent: warnSpin.value
    property alias cfg_nagMinutes: nagSpin.value
    property alias cfg_dayStart: daySpin.value
    property alias cfg_remindMinutes: remindSpin.value
    property alias cfg_sound: soundCheck.checked
    property alias cfg_extra: extraField.text
    property alias cfg_ignore: ignoreField.text
    property int cfg_limitMinutes: 840
    property string cfg_language: "en"

    readonly property bool german: cfg_language === "de"
    function tr(en, de) { return german ? de : en }

    component Hint: QQC2.Label {
        font: Kirigami.Theme.smallFont
        opacity: 0.7
        wrapMode: Text.WordWrap
        Layout.fillWidth: true
        Layout.maximumWidth: Kirigami.Units.gridUnit * 24
    }

    Kirigami.FormLayout {
        QQC2.ComboBox {
            Kirigami.FormData.label: page.tr("Language:", "Sprache:")
            model: [{ text: "English", value: "en" }, { text: "Deutsch", value: "de" }]
            textRole: "text"
            valueRole: "value"
            Component.onCompleted: currentIndex = Math.max(0, indexOfValue(page.cfg_language))
            onActivated: page.cfg_language = currentValue
        }
        QQC2.TextField {
            id: titleField
            Kirigami.FormData.label: page.tr("Heading:", "Überschrift:")
            Layout.fillWidth: true
            placeholderText: page.tr("Playtime", "Spielzeit")
        }
        QQC2.CheckBox {
            id: gamesCheck
            Kirigami.FormData.label: page.tr("Games:", "Spiele:")
            text: page.tr("List the most played games", "Meistgespielte Spiele auflisten")
        }

        Kirigami.Separator { Kirigami.FormData.isSection: true }

        QQC2.SpinBox {
            // Half-hour steps
            Kirigami.FormData.label: page.tr("Limit per 7 days:", "Limit pro 7 Tage:")
            from: 1; to: 336
            value: Math.round(page.cfg_limitMinutes / 30)
            onValueModified: page.cfg_limitMinutes = value * 30
            textFromValue: (v) => (v / 2).toLocaleString(Qt.locale(), "f", v % 2 ? 1 : 0) + " h"
            valueFromText: (t) => Math.round(parseFloat(t.replace(",", ".")) * 2)
        }
        Hint {
            text: page.tr("Counts today and the six days before, without a weekly reset. That is "
                          + Math.round(page.cfg_limitMinutes / 7) + " minutes per day on average.",
                          "Zählt heute und die sechs Tage davor, ohne Wochen-Neustart. Das sind im Schnitt "
                          + Math.round(page.cfg_limitMinutes / 7) + " Minuten pro Tag.")
        }
        QQC2.SpinBox {
            id: warnSpin
            Kirigami.FormData.label: page.tr("Warn at:", "Warnen ab:")
            from: 10; to: 100; stepSize: 5
            textFromValue: (v) => v + " %"
            valueFromText: (t) => parseInt(t)
        }
        QQC2.SpinBox {
            id: nagSpin
            Kirigami.FormData.label: page.tr("Remind when over:", "Erinnern über dem Limit:")
            from: 0; to: 240; stepSize: 5
            textFromValue: (v) => v === 0 ? page.tr("only once", "nur einmal")
                                          : page.tr("every " + v + " min", "alle " + v + " min")
            valueFromText: (t) => parseInt(t.replace(/\D/g, "")) || 0
        }
        QQC2.SpinBox {
            id: remindSpin
            Kirigami.FormData.label: page.tr("Remind while playing:", "Erinnern beim Spielen:")
            from: 0; to: 240; stepSize: 5
            textFromValue: (v) => v === 0 ? page.tr("never", "nie")
                                          : page.tr("every " + v + " min", "alle " + v + " min")
            valueFromText: (t) => parseInt(t.replace(/\D/g, "")) || 0
        }
        Hint {
            text: page.tr("Says what is left when a game starts and then at this interval, three times as often once the warning threshold is passed.",
                          "Sagt beim Spielstart, wie viel übrig ist, und danach in diesem Abstand; ab der Warnschwelle dreimal so oft.")
        }
        QQC2.CheckBox {
            id: soundCheck
            Kirigami.FormData.label: page.tr("Sound:", "Ton:")
            text: page.tr("Alert sound with urgent warnings", "Warnton bei dringenden Warnungen")
        }
        QQC2.SpinBox {
            id: daySpin
            Kirigami.FormData.label: page.tr("Day begins at:", "Tag beginnt um:")
            from: 0; to: 23
            textFromValue: (v) => (v < 10 ? "0" : "") + v + ":00"
            valueFromText: (t) => parseInt(t)
        }
        Hint {
            text: page.tr("Play after midnight still counts for the evening before.",
                          "Spielen nach Mitternacht zählt noch zum Abend davor.")
        }

        Kirigami.Separator { Kirigami.FormData.isSection: true }

        QQC2.TextField {
            id: extraField
            Kirigami.FormData.label: page.tr("Further games:", "Weitere Spiele:")
            Layout.fillWidth: true
            placeholderText: "Minecraft=minecraft; Omega=YGO Omega"
        }
        Hint {
            text: page.tr("Steam games, Lutris games and anything using GameMode are found automatically. "
                          + "Add others as Name=text from the program's command line, separated by semicolons.",
                          "Steam-Spiele, Lutris-Spiele und alles mit GameMode werden automatisch erkannt. "
                          + "Andere als Name=Text aus der Befehlszeile des Programms eintragen, mit Semikolon getrennt.")
        }
        QQC2.TextField {
            id: ignoreField
            Kirigami.FormData.label: page.tr("Do not count:", "Nicht zählen:")
            Layout.fillWidth: true
            placeholderText: "Wallpaper Engine, 431960"
        }
        Hint {
            text: page.tr("Limit, warnings and game lists are shared by all Ember Playtime widgets.",
                          "Limit, Warnungen und Spielelisten gelten für alle Ember-Playtime-Widgets gemeinsam.")
        }
    }
}
