import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support

PlasmoidItem {
    id: root

    // Same palette as Ember Clock, plus two warning tones
    readonly property color ember: "#D15C40"
    readonly property color ash:   "#AB4C32"
    readonly property color amber: "#F2B544"
    readonly property color alarm: "#FF4534"

    readonly property bool inPanel: Plasmoid.formFactor === PlasmaCore.Types.Horizontal
                                    || Plasmoid.formFactor === PlasmaCore.Types.Vertical

    property var st: null             // last status from playtime.py
    property int seq: 0
    property bool pushing: false      // own settings are on their way to the tracker
    property bool adopting: false     // settings are being taken over from the tracker
    readonly property string script: Qt.resolvedUrl("../code/playtime.py").toString().replace("file://", "")

    readonly property int level: st ? st.level : 0          // 0 fine, 1 close, 2 over
    readonly property color tone: level === 2 ? alarm : level === 1 ? amber : ember
    readonly property string playing: st && st.playing ? st.playing : ""

    preferredRepresentation: inPanel ? compactRepresentation : fullRepresentation
    Plasmoid.backgroundHints: inPanel ? PlasmaCore.Types.DefaultBackground : PlasmaCore.Types.NoBackground
    Plasmoid.icon: "input-gaming"
    toolTipMainText: Plasmoid.configuration.title || tr("Playtime", "Spielzeit")
    toolTipSubText: st ? tr(fmt(st.used) + " of " + fmt(st.limit) + " in 7 days",
                            fmt(st.used) + " von " + fmt(st.limit) + " in 7 Tagen") : ""

    readonly property bool german: Plasmoid.configuration.language === "de"
    function tr(en, de) { return german ? de : en }
    readonly property var weekdays: german ? ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]
                                           : ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }

    function fmt(seconds) {
        var m = Math.max(0, Math.round(seconds / 60))
        var h = Math.floor(m / 60)
        m = m % 60
        return h > 0 ? h + "h " + (m < 10 ? "0" : "") + m + "m" : m + "m"
    }

    // ---- tracker ----------------------------------------------------------

    // The limit and the game lists live in the tracker's settings file, so
    // that warnings also work without a widget and all widgets agree.
    readonly property var shared: ({
        limit_minutes: Plasmoid.configuration.limitMinutes,
        warn_percent: Plasmoid.configuration.warnPercent,
        nag_minutes: Plasmoid.configuration.nagMinutes,
        remind_minutes: Plasmoid.configuration.remindMinutes,
        sound: Plasmoid.configuration.sound,
        day_start: Plasmoid.configuration.dayStart,
        extra: Plasmoid.configuration.extra,
        ignore: Plasmoid.configuration.ignore,
        language: Plasmoid.configuration.language
    })
    readonly property var keys: ({
        limit_minutes: "limitMinutes", warn_percent: "warnPercent", nag_minutes: "nagMinutes",
        remind_minutes: "remindMinutes", sound: "sound",
        day_start: "dayStart", extra: "extra", ignore: "ignore", language: "language"
    })
    onSharedChanged: if (!adopting && st) push()

    function refresh() {
        exec.connectSource("python3 -B " + q(script) + " status #" + (++seq))
    }

    function push() {
        var args = ""
        for (var k in shared) args += " " + q(k + "=" + shared[k])
        pushing = true
        exec.connectSource("python3 -B " + q(script) + " config" + args + " #push" + (++seq))
    }

    function adopt(cfg) {
        adopting = true
        for (var k in keys)
            if (cfg[k] !== undefined && Plasmoid.configuration[keys[k]] !== cfg[k])
                Plasmoid.configuration[keys[k]] = cfg[k]
        adopting = false
    }

    P5Support.DataSource {
        id: exec
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            var mine = sourceName.indexOf("#push") !== -1
            if (root.pushing && !mine) return          // older than the settings just sent
            if (mine) root.pushing = false
            var info = null
            try { info = JSON.parse(data["stdout"] || "") } catch (e) {}
            if (!info) return
            root.adopt(info.config)
            root.st = info
        }
    }

    Timer {
        interval: 30000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    component Label: Text {
        color: root.ember
        font.family: "Cinzel"
        font.pixelSize: 14
        elide: Text.ElideRight
    }

    // ---- panel icon -------------------------------------------------------

    // Icon plus the time that is left; in a vertical panel only the icon.
    compactRepresentation: MouseArea {
        id: compact
        readonly property bool wide: Plasmoid.formFactor === PlasmaCore.Types.Horizontal && root.st !== null
        Layout.minimumWidth: wide ? height + leftText.implicitWidth + 8 : height
        Layout.preferredWidth: Layout.minimumWidth
        hoverEnabled: true
        onClicked: root.expanded = !root.expanded
        Kirigami.Icon {
            id: glyph
            anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
            width: height
            source: Plasmoid.icon
            active: compact.containsMouse
        }
        Text {
            id: leftText
            visible: compact.wide
            anchors { left: glyph.right; leftMargin: 4; verticalCenter: parent.verticalCenter }
            text: !root.st ? "" : root.st.remaining >= 0 ? root.fmt(root.st.remaining)
                                                        : "-" + root.fmt(-root.st.remaining)
            color: root.level > 0 ? root.tone : Kirigami.Theme.textColor
            font.family: Kirigami.Theme.defaultFont.family
            font.pixelSize: Math.max(11, Math.round(compact.height * 0.38))
            font.weight: root.level > 0 ? Font.Bold : Font.Normal
        }
        Rectangle {
            visible: root.level > 0 && !compact.wide
            anchors { right: parent.right; top: parent.top }
            width: Math.max(6, parent.height * 0.3); height: width; radius: width / 2
            color: root.tone
        }
    }

    // ---- desktop view -----------------------------------------------------

    fullRepresentation: Item {
        Layout.minimumWidth: 320
        Layout.minimumHeight: column.implicitHeight + 36
        Layout.preferredWidth: 460
        Layout.preferredHeight: column.implicitHeight + 36

        Rectangle {
            visible: !root.inPanel
            anchors { left: parent.left; right: parent.right; top: parent.top }
            height: Math.min(parent.height, column.implicitHeight + 36)
            radius: 14
            color: Qt.rgba(0, 0, 0, 0.55)
            border.color: Qt.rgba(root.tone.r, root.tone.g, root.tone.b, root.level > 0 ? 0.7 : 0.35)
            border.width: 1
        }

        Column {
            id: column
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 18 }
            spacing: 12

            // Heading, and the running game on the right
            Item {
                width: parent.width; height: 30
                Label {
                    id: heading
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    text: (Plasmoid.configuration.title || root.tr("Playtime", "Spielzeit")).toUpperCase()
                    font.pixelSize: 22
                    font.letterSpacing: 4
                    font.weight: Font.DemiBold
                }
                Label {
                    id: nowPlaying
                    visible: root.playing !== ""
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    width: Math.min(implicitWidth, parent.width - heading.width - 36)
                    horizontalAlignment: Text.AlignRight
                    text: root.playing + (root.st ? "  " + root.fmt(root.st.session) : "")
                    font.pixelSize: 13
                }
                Rectangle {
                    visible: nowPlaying.visible
                    anchors { right: nowPlaying.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                    width: 8; height: 8; radius: 4
                    color: root.tone
                    SequentialAnimation on opacity {
                        running: nowPlaying.visible
                        loops: Animation.Infinite
                        NumberAnimation { to: 0.25; duration: 900 }
                        NumberAnimation { to: 1; duration: 900 }
                    }
                }
            }

            // Used time against the limit
            Item {
                width: parent.width; height: 44
                Label {
                    id: usedText
                    anchors { left: parent.left; bottom: parent.bottom }
                    text: root.st ? root.fmt(root.st.used) : "–"
                    color: root.tone
                    font.pixelSize: 38
                    font.weight: Font.DemiBold
                }
                Label {
                    anchors { left: usedText.right; leftMargin: 8; baseline: usedText.baseline }
                    text: root.st ? "/ " + root.fmt(root.st.limit) : ""
                    color: root.ash
                    font.pixelSize: 18
                }
                Label {
                    anchors { right: parent.right; baseline: usedText.baseline }
                    visible: root.st !== null
                    text: !root.st ? ""
                        : root.st.remaining >= 0 ? root.tr(root.fmt(root.st.remaining) + " left",
                                                           "noch " + root.fmt(root.st.remaining))
                        : root.tr(root.fmt(-root.st.remaining) + " over", root.fmt(-root.st.remaining) + " drüber")
                    color: root.tone
                    font.pixelSize: 16
                }
            }

            // Bar with a tick where the warning starts
            Item {
                width: parent.width; height: 10
                Rectangle {
                    id: track
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width; height: 6; radius: 3
                    color: Qt.rgba(root.ash.r, root.ash.g, root.ash.b, 0.35)
                }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    height: 6; radius: 3
                    width: root.st ? track.width * Math.min(1, root.st.used / root.st.limit) : 0
                    color: root.tone
                    Behavior on width { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }
                }
                Rectangle {
                    visible: root.st !== null && root.st.warn_at < root.st.limit
                    x: root.st ? track.width * root.st.warn_at / root.st.limit : 0
                    width: 2; height: parent.height
                    color: root.amber
                    opacity: 0.8
                }
            }

            // The seven days of the window; the line marks the daily average
            // that exactly uses up the limit.
            Item {
                id: chart
                width: parent.width; height: 96
                readonly property real barArea: 56
                readonly property real mean: root.st ? root.st.limit / 7 : 1
                readonly property real peak: {
                    var m = mean
                    if (root.st) for (var i = 0; i < root.st.days.length; i++) m = Math.max(m, root.st.days[i].seconds)
                    return m
                }
                Row {
                    anchors.fill: parent
                    Repeater {
                        model: root.st ? root.st.days : []
                        Item {
                            id: day
                            required property var modelData
                            required property int index
                            readonly property bool today: index === 6
                            width: chart.width / 7; height: chart.height
                            Label {
                                anchors { horizontalCenter: parent.horizontalCenter; bottom: bar.top; bottomMargin: 3 }
                                visible: day.modelData.seconds >= 60
                                text: root.fmt(day.modelData.seconds)
                                color: day.today ? root.tone : root.ash
                                font.pixelSize: 11
                            }
                            Rectangle {
                                id: bar
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: 18 + chart.barArea - height
                                width: Math.min(34, parent.width - 14); radius: 3
                                height: Math.max(2, chart.barArea * day.modelData.seconds / chart.peak)
                                color: day.today ? root.tone : root.ash
                                opacity: day.today ? 1 : 0.75
                            }
                            Label {
                                anchors { horizontalCenter: parent.horizontalCenter; top: bar.bottom; topMargin: 5 }
                                text: root.weekdays[day.modelData.weekday]
                                color: day.today ? root.ember : root.ash
                                font.pixelSize: 12
                                font.weight: day.today ? Font.DemiBold : Font.Normal
                            }
                        }
                    }
                }
                Rectangle {
                    visible: root.st !== null
                    y: 18 + chart.barArea * (1 - chart.mean / chart.peak)
                    width: parent.width; height: 1
                    color: root.ember
                    opacity: 0.35
                }
            }

            Label {
                width: parent.width
                visible: root.st !== null
                wrapMode: Text.WordWrap
                elide: Text.ElideNone
                color: root.level === 2 ? root.tone : root.ash
                font.pixelSize: 13
                text: {
                    if (!root.st) return ""
                    if (!root.st.tracker)
                        return root.tr("Tracker is not running. Start it with: playtime.py install",
                                       "Tracker läuft nicht. Starten mit: playtime.py install")
                    var at = root.st.rollover
                    if (root.st.level === 2) {
                        var n = root.st.clear_in_days
                        return n <= 1 ? root.tr("Under the limit again tomorrow at " + at,
                                                "Ab morgen " + at + " wieder unter dem Limit")
                                      : root.tr("Under the limit again in " + n + " days",
                                                "In " + n + " Tagen wieder unter dem Limit")
                    }
                    var avg = root.tr("Ø " + root.fmt(root.st.used / 7) + " a day",
                                      "Ø " + root.fmt(root.st.used / 7) + " pro Tag")
                    if (root.st.frees >= 60)
                        avg += "  ·  " + root.tr(root.fmt(root.st.frees) + " come back at " + at,
                                                 root.fmt(root.st.frees) + " werden um " + at + " frei")
                    return avg
                }
            }

            // Most played in the window
            Column {
                width: parent.width
                spacing: 4
                visible: Plasmoid.configuration.showGames && root.st !== null && root.st.games.length > 0
                Repeater {
                    model: root.st && Plasmoid.configuration.showGames ? root.st.games : []
                    Item {
                        id: game
                        required property var modelData
                        width: parent.width; height: 18
                        Label {
                            anchors { left: parent.left; right: time.left; rightMargin: 12; verticalCenter: parent.verticalCenter }
                            text: game.modelData.name
                            font.pixelSize: 13
                        }
                        Label {
                            id: time
                            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                            text: root.fmt(game.modelData.seconds)
                            color: root.ash
                            font.pixelSize: 13
                        }
                    }
                }
            }
        }
    }
}
