import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support

PlasmoidItem {
    id: root

    // Same palette as Ember Clock
    readonly property color ember: "#D15C40"
    readonly property color ash:   "#AB4C32"

    // On the desktop the controls are shown directly; in a panel the widget is
    // an icon that opens them as a popup.
    readonly property bool inPanel: Plasmoid.formFactor === PlasmaCore.Types.Horizontal
                                    || Plasmoid.formFactor === PlasmaCore.Types.Vertical

    property string groupId: ""       // the room's grouped_light, for the room controls
    property real groupBri: 100
    property string problem: ""
    property bool anyOn: false
    property bool dancing: false      // Caramelldansen mode is running
    property string openLid: ""       // light whose colour controls are unfolded

    // Connection to the background helper (huebridge.py serve)
    property int port: 0
    property string token: ""
    property int version: -1
    property int listenGen: 0
    property int seq: 0
    property double holdUntil: 0      // pushes arriving before this wait in heldState
    property var heldState: null
    readonly property string codeDir: Qt.resolvedUrl("../code/").toString().replace("file://", "")

    preferredRepresentation: inPanel ? compactRepresentation : fullRepresentation
    Plasmoid.backgroundHints: inPanel ? PlasmaCore.Types.DefaultBackground : PlasmaCore.Types.NoBackground
    Plasmoid.icon: anyOn ? "redshift-status-on" : "redshift-status-off"
    toolTipMainText: Plasmoid.configuration.title || tr("Lights", "Licht")
    toolTipSubText: problem !== "" ? problem
                  : tr("Middle-click switches the room", "Mittelklick schaltet den Raum")

    ListModel { id: lightModel }
    ListModel { id: sceneModel }

    // English by default; German when the widget's language setting says so.
    readonly property bool german: Plasmoid.configuration.language === "de"
    function tr(en, de) { return german ? de : en }

    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }

    function recount() {
        var on = false
        for (var i = 0; i < lightModel.count; i++) if (lightModel.get(i).isOn) on = true
        anyOn = on
    }

    // Update a model in place so a slider being dragged keeps its delegate.
    function sync(model, rows, key) {
        for (var j = 0; j < rows.length; j++) {
            if (j < model.count && model.get(j)[key] === rows[j][key]) model.set(j, rows[j])
            else if (j < model.count) { model.remove(j); model.insert(j, rows[j]) }
            else model.append(rows[j])
        }
        while (model.count > rows.length) model.remove(model.count - 1)
    }

    // ---- helper connection ------------------------------------------------

    function ensure() {
        starter.connectSource("python3 -B " + q(codeDir + "huebridge.py") + " ensure 2>/dev/null #" + (++seq))
    }

    P5Support.DataSource {
        id: starter
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            var info = null
            try { info = JSON.parse(data["stdout"] || "") } catch (e) {}
            if (!info || !info.port) {
                root.problem = root.tr("Helper did not start", "Helfer startet nicht")
                retry.restart()
                return
            }
            root.port = info.port
            root.token = info.token
            root.version = -1
            root.listen()
        }
    }

    Timer { id: retry; interval: 3000; onTriggered: root.ensure() }

    // Long poll: the helper answers as soon as something changed on the bridge.
    function listen() {
        if (port === 0) return
        var mine = ++listenGen
        var xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== XMLHttpRequest.DONE || mine !== root.listenGen) return
            if (xhr.status === 200) {
                root.receive(xhr.responseText)
                root.listen()
            } else {
                root.port = 0
                if (xhr.status !== 403) root.problem = root.tr("Bridge helper not running", "Bridge-Helfer läuft nicht")
                retry.restart()
            }
        }
        xhr.open("GET", "http://127.0.0.1:" + port + "/state?v=" + version
                        + "&room=" + encodeURIComponent(Plasmoid.configuration.roomName || ""))
        xhr.setRequestHeader("X-Token", token)
        xhr.send()
    }

    function post(path, payload) {
        if (port === 0) return
        var xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState === XMLHttpRequest.DONE && xhr.status !== 200)
                root.problem = root.tr("Command failed", "Befehl fehlgeschlagen")
        }
        xhr.open("POST", "http://127.0.0.1:" + port + path)
        xhr.setRequestHeader("X-Token", token)
        xhr.setRequestHeader("Content-Type", "application/json")
        xhr.send(JSON.stringify(payload))
    }

    function receive(text) {
        var st
        try { st = JSON.parse(text) } catch (e) { return }
        version = st.v
        // Right after an own change the bridge still reports in-between
        // values; keep the newest push and apply it once things settled.
        if (Date.now() < holdUntil) { heldState = st; return }
        applyState(st)
    }

    Timer {
        id: settle
        interval: 750
        onTriggered: if (root.heldState) { var st = root.heldState; root.heldState = null; root.applyState(st) }
    }

    function applyState(st) {
        dancing = !!st.dancing
        if (st.error === "room") {
            problem = tr("Room \"" + Plasmoid.configuration.roomName + "\" not found. Available: ",
                         "Raum „" + Plasmoid.configuration.roomName + "“ nicht gefunden. Vorhanden: ") + (st.rooms || []).join(", ")
            return
        }
        if (st.error === "config") {
            problem = tr("Not paired yet. Press the bridge button, then run: huebridge.py pair <bridge-ip>",
                         "Noch nicht gekoppelt. Bridge-Knopf drücken, dann: huebridge.py pair <Bridge-IP>")
            return
        }
        if (st.error === "cert") {
            problem = tr("The bridge's certificate changed. If that is expected run: huebridge.py trust",
                         "Das Zertifikat der Bridge hat sich geändert. Falls erwartet: huebridge.py trust")
            return
        }
        if (st.error || !st.lights) { problem = tr("Bridge not reachable", "Bridge nicht erreichbar"); return }
        if (dancing) return                       // the lights are busy flashing
        problem = st.lights.length === 0 ? tr("No lights found", "Keine Lampen gefunden") : ""
        groupId = st.group || ""
        groupBri = st.groupBri
        sync(lightModel, st.lights, "lid")
        sync(sceneModel, st.scenes || [], "sid")
        recount()
    }

    // ---- actions ----------------------------------------------------------

    function put(type, id, body) {
        holdUntil = Date.now() + 700
        settle.restart()
        post("/put", { type: type, id: id, body: body })
    }

    function setLight(index, on) {
        var l = lightModel.get(index)
        lightModel.setProperty(index, "isOn", on)
        recount()
        put("light", l.lid, { on: { on: on } })
    }

    function setBrightness(index, value) {
        var l = lightModel.get(index)
        var v = Math.max(1, Math.min(100, Math.round(value)))
        lightModel.setProperty(index, "bri", v)
        lightModel.setProperty(index, "isOn", true)
        recount()
        put("light", l.lid, { on: { on: true }, dimming: { brightness: v }, dynamics: { duration: 100 } })
    }

    // Slider position 0..100 runs from warm (left) to cool (right).
    function setTemperature(index, value) {
        var l = lightModel.get(index)
        var mirek = Math.round(l.ctMax - Math.max(0, Math.min(100, value)) / 100 * (l.ctMax - l.ctMin))
        lightModel.setProperty(index, "ct", mirek)
        lightModel.setProperty(index, "isOn", true)
        recount()
        put("light", l.lid, { on: { on: true }, color_temperature: { mirek: mirek }, dynamics: { duration: 100 } })
    }

    function setColor(index, swatch) {
        var l = lightModel.get(index)
        lightModel.setProperty(index, "color", swatch.hex)
        lightModel.setProperty(index, "ct", 0)
        lightModel.setProperty(index, "isOn", true)
        recount()
        put("light", l.lid, { on: { on: true }, color: { xy: { x: swatch.x, y: swatch.y } } })
    }

    function setAll(on) {
        for (var i = 0; i < lightModel.count; i++) lightModel.setProperty(i, "isOn", on)
        recount()
        if (groupId !== "") put("grouped_light", groupId, { on: { on: on } })
        else for (var j = 0; j < lightModel.count; j++) put("light", lightModel.get(j).lid, { on: { on: on } })
    }

    function setRoomBrightness(value) {
        var v = Math.max(1, Math.min(100, Math.round(value)))
        groupBri = v
        for (var i = 0; i < lightModel.count; i++) {
            lightModel.setProperty(i, "isOn", true)
            lightModel.setProperty(i, "bri", v)
        }
        recount()
        put("grouped_light", groupId, { on: { on: true }, dimming: { brightness: v }, dynamics: { duration: 400 } })
    }

    function setScene(index) {
        for (var i = 0; i < sceneModel.count; i++) sceneModel.setProperty(i, "active", i === index)
        for (var j = 0; j < lightModel.count; j++) lightModel.setProperty(j, "isOn", true)
        recount()
        put("scene", sceneModel.get(index).sid, { recall: { action: "active" } })
    }

    // Caramelldansen: the helper runs a script that flashes the lights on the
    // beat and puts the previous state back when it ends or is stopped.
    function toggleDance() {
        var ids = []
        for (var i = 0; i < lightModel.count; i++) ids.push(lightModel.get(i).lid)
        if (ids.length === 0) return
        post("/dance", { action: dancing ? "stop" : "start", ids: ids })
        if (!dancing) dancing = true
    }

    Component.onCompleted: ensure()

    Connections {
        target: Plasmoid.configuration
        function onRoomNameChanged() { root.groupId = ""; root.version = -1; root.listen() }
    }

    // ---- small building blocks -------------------------------------------

    readonly property var swatches: [
        { hex: "#ff3b3b", x: 0.675, y: 0.322 },
        { hex: "#ff9a3b", x: 0.580, y: 0.390 },
        { hex: "#ffe14a", x: 0.440, y: 0.500 },
        { hex: "#4be36a", x: 0.210, y: 0.670 },
        { hex: "#31d7e8", x: 0.160, y: 0.330 },
        { hex: "#4a6bff", x: 0.153, y: 0.060 },
        { hex: "#b24bff", x: 0.250, y: 0.100 },
        { hex: "#ff5fb7", x: 0.450, y: 0.200 }
    ]

    component Label: Text {
        color: root.ember
        font.family: "Cinzel"
        style: Text.Raised
        styleColor: "#000000"
        elide: Text.ElideRight
    }

    component Toggle: Item {
        id: tg
        property bool checked: false
        signal toggled(bool on)
        width: 46; height: 24
        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: tg.checked ? Qt.rgba(root.ember.r, root.ember.g, root.ember.b, 0.85) : "transparent"
            border.color: tg.checked ? root.ember : root.ash
            border.width: 1.5
            Behavior on color { ColorAnimation { duration: 150 } }
        }
        Rectangle {
            width: 16; height: 16; radius: 8
            y: 4
            x: tg.checked ? parent.width - width - 4 : 4
            color: tg.checked ? "#1a0d0a" : root.ash
            Behavior on x { NumberAnimation { duration: 150; easing.type: Easing.OutQuad } }
        }
        MouseArea {
            anchors.fill: parent
            anchors.margins: -6
            cursorShape: Qt.PointingHandCursor
            onClicked: tg.toggled(!tg.checked)
        }
    }

    component Dimmer: Item {
        id: dm
        property real value: 100          // 0..100, from the model
        property bool lit: true
        property bool warmCool: false     // colour temperature track instead of a fill
        property real lowest: 1
        property real shown: drag.pressed ? dragValue : value
        property real dragValue: 0
        signal moved(real v)
        height: 24
        opacity: lit ? 1 : 0.45

        function fromX(x) { return Math.max(lowest, Math.min(100, (x - 8) / Math.max(1, width - 16) * 100)) }

        Rectangle {
            id: track
            anchors.verticalCenter: parent.verticalCenter
            x: 8; width: parent.width - 16; height: 4; radius: 2
            color: Qt.rgba(root.ash.r, root.ash.g, root.ash.b, 0.35)
        }
        Rectangle {
            visible: dm.warmCool
            anchors.fill: track
            radius: 2
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "#ff9d3c" }
                GradientStop { position: 0.55; color: "#fff1dc" }
                GradientStop { position: 1.0; color: "#bcd6ff" }
            }
        }
        Rectangle {
            visible: !dm.warmCool
            anchors.verticalCenter: parent.verticalCenter
            x: 8; height: 4; radius: 2
            width: track.width * dm.shown / 100
            color: root.ember
        }
        Rectangle {
            width: 14; height: 14; radius: 7
            anchors.verticalCenter: parent.verticalCenter
            x: 8 + track.width * dm.shown / 100 - 7
            color: dm.warmCool ? "#fff4e6" : root.ember
            border.color: "#1a0d0a"; border.width: 1
        }
        Timer {
            id: throttle
            interval: 100
            onTriggered: if (drag.pressed) dm.moved(dm.dragValue)
        }
        MouseArea {
            id: drag
            anchors.fill: parent
            preventStealing: true
            cursorShape: Qt.PointingHandCursor
            onPressed: (m) => { dm.dragValue = dm.fromX(m.x); dm.moved(dm.dragValue); throttle.restart() }
            onPositionChanged: (m) => { dm.dragValue = dm.fromX(m.x); if (!throttle.running) throttle.start() }
            onReleased: (m) => { throttle.stop(); dm.moved(dm.fromX(m.x)) }
            onWheel: (w) => dm.moved(Math.max(dm.lowest, Math.min(100, dm.value + (w.angleDelta.y > 0 ? 10 : -10))))
        }
    }

    // ---- panel icon -------------------------------------------------------

    compactRepresentation: MouseArea {
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        onClicked: (m) => {
            if (m.button === Qt.MiddleButton) root.setAll(!root.anyOn)
            else root.expanded = !root.expanded
        }
        Kirigami.Icon {
            anchors.fill: parent
            source: Plasmoid.icon
            active: parent.containsMouse
        }
    }

    // ---- controls ---------------------------------------------------------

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
            border.color: Qt.rgba(root.ember.r, root.ember.g, root.ember.b, 0.35)
            border.width: 1
        }

        Column {
            id: column
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 18 }
            spacing: 12

            Item {
                width: parent.width; height: 30
                Label {
                    id: heading
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.38
                    text: (Plasmoid.configuration.title || root.tr("Lights", "Licht")).toUpperCase()
                    font.pixelSize: 22
                    font.letterSpacing: 4
                    font.weight: Font.DemiBold
                }
                Dimmer {
                    anchors { left: heading.right; leftMargin: 8; right: master.left; rightMargin: 12; verticalCenter: parent.verticalCenter }
                    visible: root.groupId !== ""
                    value: root.groupBri
                    lit: root.anyOn
                    onMoved: (v) => root.setRoomBrightness(v)
                }
                Toggle {
                    id: master
                    anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                    checked: root.anyOn
                    onToggled: (on) => root.setAll(on)
                }
            }

            Rectangle {
                width: parent.width; height: 1
                color: Qt.rgba(root.ember.r, root.ember.g, root.ember.b, 0.3)
            }

            Repeater {
                model: lightModel
                Column {
                    id: row
                    required property int index
                    required property string lid
                    required property string name
                    required property bool isOn
                    required property real bri
                    required property bool dimmable
                    required property bool hasCt
                    required property real ct
                    required property real ctMin
                    required property real ctMax
                    required property bool hasColor
                    required property string color
                    required property bool reachable
                    readonly property bool open: root.openLid === lid && (hasCt || hasColor)
                    width: column.width
                    spacing: 6
                    opacity: reachable ? 1 : 0.4

                    Item {
                        width: parent.width; height: 30

                        // The light's current colour; click unfolds the colour controls.
                        Rectangle {
                            id: dot
                            anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                            width: 14; height: 14; radius: 7
                            color: row.isOn ? row.color : "transparent"
                            border.color: row.open ? "#ffffff" : root.ash
                            border.width: 1
                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -8
                                enabled: row.hasCt || row.hasColor
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.openLid = row.open ? "" : row.lid
                            }
                        }
                        Label {
                            id: nameLabel
                            anchors { left: dot.right; leftMargin: 10; verticalCenter: parent.verticalCenter }
                            width: parent.width * 0.38 - 24
                            text: row.reachable ? row.name : row.name + " · " + root.tr("offline", "offline")
                            font.pixelSize: 16
                            color: row.isOn ? root.ember : root.ash
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.setLight(row.index, !row.isOn)
                            }
                        }
                        Dimmer {
                            anchors { left: nameLabel.right; leftMargin: 8; right: sw.left; rightMargin: 12; verticalCenter: parent.verticalCenter }
                            visible: row.dimmable
                            value: row.bri
                            lit: row.isOn
                            onMoved: (v) => root.setBrightness(row.index, v)
                        }
                        Toggle {
                            id: sw
                            anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                            checked: row.isOn
                            onToggled: (on) => root.setLight(row.index, on)
                        }
                    }

                    Dimmer {
                        visible: row.open && row.hasCt
                        x: 16; width: parent.width - 16
                        warmCool: true
                        lowest: 0
                        // No temperature while the light shows a colour: park the handle in the middle.
                        value: row.ct > 0 ? (row.ctMax - row.ct) / Math.max(1, row.ctMax - row.ctMin) * 100 : 50
                        lit: row.isOn
                        onMoved: (v) => root.setTemperature(row.index, v)
                    }

                    Row {
                        visible: row.open && row.hasColor
                        x: 24
                        spacing: 12
                        Repeater {
                            model: root.swatches
                            Rectangle {
                                required property var modelData
                                width: 22; height: 22; radius: 11
                                color: modelData.hex
                                border.color: "#1a0d0a"; border.width: 1
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.setColor(row.index, parent.modelData)
                                }
                            }
                        }
                    }
                }
            }

            Flow {
                width: parent.width
                spacing: 8
                visible: Plasmoid.configuration.showScenes && sceneModel.count > 0
                Repeater {
                    model: sceneModel
                    Rectangle {
                        id: chip
                        required property int index
                        required property string name
                        required property bool active
                        width: chipText.implicitWidth + 22; height: 28; radius: 14
                        color: chip.active ? Qt.rgba(root.ember.r, root.ember.g, root.ember.b, 0.85)
                                           : (chipArea.containsMouse ? Qt.rgba(root.ember.r, root.ember.g, root.ember.b, 0.2) : "transparent")
                        border.color: chip.active ? root.ember : root.ash
                        border.width: 1
                        Text {
                            id: chipText
                            anchors.centerIn: parent
                            text: chip.name
                            font.family: "Cinzel"
                            font.pixelSize: 13
                            color: chip.active ? "#1a0d0a" : root.ember
                        }
                        MouseArea {
                            id: chipArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.setScene(chip.index)
                        }
                    }
                }
            }

            Rectangle {
                id: danceChip
                property int step: 0
                readonly property var party: ["#ff3b3b", "#b24bff", "#31d7e8", "#ffe14a", "#ff5fb7", "#4be36a", "#4a6bff", "#ff9a3b"]
                width: parent.width; height: 30; radius: 15
                visible: lightModel.count > 0
                color: root.dancing ? party[step % party.length]
                                    : (danceArea.containsMouse ? Qt.rgba(root.ember.r, root.ember.g, root.ember.b, 0.2) : "transparent")
                border.color: root.dancing ? "#ffffff" : root.ash
                border.width: 1
                Timer {
                    interval: 364                 // the song's beat
                    running: root.dancing; repeat: true
                    onTriggered: danceChip.step++
                }
                Text {
                    anchors.centerIn: parent
                    text: root.dancing ? "♪  Caramelldansen  ♪   " + root.tr("Stop", "Stopp") : "♪  Caramelldansen  ♪"
                    font.family: "Cinzel"
                    font.pixelSize: 14
                    font.letterSpacing: 1
                    font.weight: root.dancing ? Font.Bold : Font.Normal
                    color: root.dancing ? "#1a0d0a" : root.ember
                }
                MouseArea {
                    id: danceArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleDance()
                }
            }

            Label {
                width: parent.width
                visible: root.problem !== ""
                text: root.problem
                font.pixelSize: 13
                color: root.ash
                wrapMode: Text.WordWrap
                elide: Text.ElideNone
            }
        }
    }
}
