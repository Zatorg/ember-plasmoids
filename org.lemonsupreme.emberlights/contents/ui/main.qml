import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as P5Support

PlasmoidItem {
    id: root

    // Same palette as Ember Clock
    readonly property color ember: "#D15C40"
    readonly property color ash:   "#AB4C32"
    property string groupId: ""       // the room's grouped_light, for the master switch
    property string problem: ""
    property bool anyOn: false
    property double holdUntil: 0      // polls arriving before this are stale
    property int seq: 0
    property bool dancing: false      // Caramelldansen mode is running
    readonly property string codeDir: Qt.resolvedUrl("../code/").toString().replace("file://", "")
    // -B: no __pycache__ inside the widget folder
    readonly property string hue: "python3 -B " + q(codeDir + "huebridge.py")

    preferredRepresentation: fullRepresentation
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground

    Layout.minimumWidth: 320
    Layout.minimumHeight: column.implicitHeight + 36
    Layout.preferredWidth: 460
    Layout.preferredHeight: column.implicitHeight + 36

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

    // huebridge.py prints {group, lights: [...], scenes: [...]} or {error}.
    function applyState(stdout) {
        var st
        try { st = JSON.parse(stdout) } catch (e) { problem = tr("Bridge not reachable", "Bridge nicht erreichbar"); return }
        if (st.error === "room") {
            problem = tr("Room \"" + Plasmoid.configuration.roomName + "\" not found. Available: ",
                         "Raum „" + Plasmoid.configuration.roomName + "“ nicht gefunden. Vorhanden: ") + (st.rooms || []).join(", ")
            return
        }
        if (st.error || !st.lights) { problem = tr("Bridge not reachable", "Bridge nicht erreichbar"); return }
        problem = st.lights.length === 0 ? tr("No lights found", "Keine Lampen gefunden") : ""
        groupId = st.group || ""
        sync(lightModel, st.lights, "lid")
        sync(sceneModel, st.scenes || [], "sid")
        recount()
    }

    function poll() {
        reader.connectSource(hue + " state " + q(Plasmoid.configuration.roomName || "") + " 2>/dev/null")
    }

    // Send a change, keep the optimistic UI for a moment, then re-read the truth.
    function put(type, id, body) {
        holdUntil = Date.now() + 2500
        runner.connectSource(hue + " put " + type + " " + q(id) + " " + q(JSON.stringify(body)) + " 2>&1 #" + (++seq))
        settle.restart()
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

    function setAll(on) {
        for (var i = 0; i < lightModel.count; i++) lightModel.setProperty(i, "isOn", on)
        recount()
        if (groupId !== "") put("grouped_light", groupId, { on: { on: on } })
        else for (var j = 0; j < lightModel.count; j++) put("light", lightModel.get(j).lid, { on: { on: on } })
    }

    function setScene(index) {
        for (var i = 0; i < sceneModel.count; i++) sceneModel.setProperty(i, "active", i === index)
        for (var j = 0; j < lightModel.count; j++) lightModel.setProperty(j, "isOn", true)
        recount()
        put("scene", sceneModel.get(index).sid, { recall: { action: "active" } })
    }

    // Caramelldansen: a helper script flashes the lights on the beat and puts
    // the previous state back when it is stopped (or after five minutes).
    function toggleDance() {
        if (dancing) {
            runner.connectSource("pkill -TERM -f '[c]aramelldansen.py' #" + (++seq))
            return
        }
        var ids = []
        for (var i = 0; i < lightModel.count; i++) ids.push(q(lightModel.get(i).lid))
        if (ids.length === 0) return
        dancing = true
        dancer.connectSource("exec python3 -B " + q(codeDir + "caramelldansen.py") + " " + ids.join(" ") + " 2>&1 #" + (++seq))
    }

    P5Support.DataSource {
        id: dancer
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            root.dancing = false
            if (data["exit code"] !== 0) root.problem = "Caramelldansen: " + ((data["stdout"] || "").trim() || root.tr("error", "Fehler"))
            root.holdUntil = Date.now() + 1200
            settle.restart()
        }
    }

    P5Support.DataSource {
        id: reader
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            if (root.dancing || Date.now() < root.holdUntil) return
            root.applyState(data["stdout"] || "")
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            if (data["exit code"] !== 0) root.problem = root.tr("Command failed", "Befehl fehlgeschlagen")
        }
    }

    Timer {
        interval: Math.max(2, Plasmoid.configuration.pollSeconds) * 1000
        running: true; repeat: true; triggeredOnStart: true
        onTriggered: root.poll()
    }
    Timer {
        id: settle
        interval: 2700
        onTriggered: root.poll()
    }

    Connections {
        target: Plasmoid.configuration
        function onRoomNameChanged() { root.groupId = ""; root.poll() }
    }

    // ---- small building blocks -------------------------------------------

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
        property real shown: drag.pressed ? dragValue : value
        property real dragValue: 0
        signal moved(real v)
        height: 24
        opacity: lit ? 1 : 0.45

        function fromX(x) { return Math.max(1, Math.min(100, (x - 8) / Math.max(1, width - 16) * 100)) }

        Rectangle {
            id: track
            anchors.verticalCenter: parent.verticalCenter
            x: 8; width: parent.width - 16; height: 4; radius: 2
            color: Qt.rgba(root.ash.r, root.ash.g, root.ash.b, 0.35)
        }
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            x: 8; height: 4; radius: 2
            width: track.width * dm.shown / 100
            color: root.ember
        }
        Rectangle {
            width: 14; height: 14; radius: 7
            anchors.verticalCenter: parent.verticalCenter
            x: 8 + track.width * dm.shown / 100 - 7
            color: root.ember
            border.color: "#1a0d0a"; border.width: 1
        }
        Timer {
            id: throttle
            interval: 120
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
            onWheel: (w) => dm.moved(Math.max(1, Math.min(100, dm.value + (w.angleDelta.y > 0 ? 10 : -10))))
        }
    }

    // ---- layout ----------------------------------------------------------

    Rectangle {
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
                anchors { left: parent.left; right: master.left; rightMargin: 12; verticalCenter: parent.verticalCenter }
                text: (Plasmoid.configuration.title || root.tr("Lights", "Licht")).toUpperCase()
                font.pixelSize: 22
                font.letterSpacing: 4
                font.weight: Font.DemiBold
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
            Item {
                id: row
                required property int index
                required property string name
                required property bool isOn
                required property real bri
                required property bool dimmable
                width: column.width; height: 30

                Label {
                    id: nameLabel
                    anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                    width: parent.width * 0.38
                    text: row.name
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
                interval: 364                 // 165 BPM, like the script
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
