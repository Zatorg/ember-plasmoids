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
    readonly property string bin: '"$HOME"/.local/bin/openhue'

    property string roomId: ""
    property string problem: ""
    property bool anyOn: false
    property double holdUntil: 0      // polls arriving before this are stale
    property int seq: 0
    property bool dancing: false      // Caramelldansen mode is running
    readonly property string putScript: Qt.resolvedUrl("../code/hue-put.sh").toString().replace("file://", "")
    readonly property string danceScript: Qt.resolvedUrl("../code/caramelldansen.py").toString().replace("file://", "")

    preferredRepresentation: fullRepresentation
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground

    Layout.minimumWidth: 320
    Layout.minimumHeight: column.implicitHeight + 36
    Layout.preferredWidth: 460
    Layout.preferredHeight: column.implicitHeight + 36

    ListModel { id: lightModel }
    ListModel { id: sceneModel }

    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }

    function inRoom(obj) {
        var want = (Plasmoid.configuration.roomName || "").trim().toLowerCase()
        if (want === "") return true
        var p = obj.Parent
        while (p) {
            if (p.Type === "room") return (p.Name || "").toLowerCase() === want
            p = p.Parent
        }
        return false
    }

    function roomOf(obj) {
        var p = obj.Parent
        while (p) { if (p.Type === "room") return p.Id; p = p.Parent }
        return ""
    }

    function recount() {
        var on = false
        for (var i = 0; i < lightModel.count; i++) if (lightModel.get(i).isOn) on = true
        anyOn = on
    }

    function applyLights(stdout) {
        var arr
        try { arr = JSON.parse(stdout) } catch (e) { problem = "Bridge nicht erreichbar"; return }
        if (!Array.isArray(arr)) { problem = "Bridge nicht erreichbar"; return }
        problem = ""
        var rows = []
        for (var i = 0; i < arr.length; i++) {
            var l = arr[i]
            if (!inRoom(l)) continue
            var h = l.HueData || {}
            var rid = roomOf(l)
            if (rid !== "") roomId = rid
            rows.push({
                lid: l.Id,
                name: l.Name || "Lampe",
                isOn: !!(h.on && h.on.on),
                bri: h.dimming ? Number(h.dimming.brightness) : 100,
                dimmable: !!h.dimming
            })
        }
        rows.sort(function (a, b) { return a.name.localeCompare(b.name) })
        // Update in place so a slider being dragged keeps its delegate.
        for (var j = 0; j < rows.length; j++) {
            if (j < lightModel.count && lightModel.get(j).lid === rows[j].lid) lightModel.set(j, rows[j])
            else if (j < lightModel.count) { lightModel.remove(j); lightModel.insert(j, rows[j]) }
            else lightModel.append(rows[j])
        }
        while (lightModel.count > rows.length) lightModel.remove(lightModel.count - 1)
        if (rows.length === 0) problem = "Keine Lampen im Raum „" + Plasmoid.configuration.roomName + "“"
        recount()
    }

    function applyScenes(stdout) {
        var arr
        try { arr = JSON.parse(stdout) } catch (e) { return }
        if (!Array.isArray(arr)) return
        var rows = []
        for (var i = 0; i < arr.length; i++) {
            var s = arr[i]
            if (!inRoom(s)) continue
            var st = s.HueData && s.HueData.status ? s.HueData.status.active : "inactive"
            rows.push({ sid: s.Id, name: s.Name || "Szene", active: st !== undefined && st !== "inactive" })
        }
        rows.sort(function (a, b) { return a.name.localeCompare(b.name) })
        sceneModel.clear()
        for (var j = 0; j < rows.length; j++) sceneModel.append(rows[j])
    }

    function pollLights() { lightReader.connectSource(bin + " get light --json 2>&1") }
    function pollScenes() { if (Plasmoid.configuration.showScenes) sceneReader.connectSource(bin + " get scene --json 2>&1") }

    // Run a change, keep the optimistic UI for a moment, then re-read the truth.
    function send(args) {
        holdUntil = Date.now() + 2500
        runner.connectSource(bin + " " + args + " 2>&1 #" + (++seq))
        settle.restart()
    }

    // Single-light changes go straight to the bridge: about 0.1 s instead of
    // the 0.3 s the openhue CLI needs, which matters while dragging a slider.
    function put(lid, body) {
        holdUntil = Date.now() + 2500
        runner.connectSource("sh " + q(putScript) + " " + q(lid) + " " + q(JSON.stringify(body)) + " #" + (++seq))
        settle.restart()
    }

    function setLight(index, on) {
        var l = lightModel.get(index)
        lightModel.setProperty(index, "isOn", on)
        recount()
        put(l.lid, { on: { on: on } })
    }

    function setBrightness(index, value) {
        var l = lightModel.get(index)
        var v = Math.max(1, Math.min(100, Math.round(value)))
        lightModel.setProperty(index, "bri", v)
        lightModel.setProperty(index, "isOn", true)
        recount()
        put(l.lid, { on: { on: true }, dimming: { brightness: v }, dynamics: { duration: 100 } })
    }

    function setAll(on) {
        for (var i = 0; i < lightModel.count; i++) lightModel.setProperty(i, "isOn", on)
        recount()
        if (roomId !== "") send("set room " + q(roomId) + (on ? " --on" : " --off"))
        else for (var j = 0; j < lightModel.count; j++) send("set light " + q(lightModel.get(j).lid) + (on ? " --on" : " --off"))
    }

    function setScene(index) {
        for (var i = 0; i < sceneModel.count; i++) sceneModel.setProperty(i, "active", i === index)
        send("set scene " + q(sceneModel.get(index).sid))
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
        dancer.connectSource("exec python3 " + q(danceScript) + " " + ids.join(" ") + " 2>&1 #" + (++seq))
    }

    P5Support.DataSource {
        id: dancer
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            root.dancing = false
            if (data["exit code"] !== 0) root.problem = "Caramelldansen: " + ((data["stdout"] || "").trim() || "Fehler")
            root.holdUntil = Date.now() + 1200
            settle.restart()
        }
    }

    P5Support.DataSource {
        id: lightReader
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            if (root.dancing || Date.now() < root.holdUntil) return
            root.applyLights(data["stdout"] || "")
        }
    }

    P5Support.DataSource {
        id: sceneReader
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            if (Date.now() < root.holdUntil) return
            root.applyScenes(data["stdout"] || "")
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            if (data["exit code"] !== 0) root.problem = "Befehl fehlgeschlagen"
        }
    }

    Timer {
        interval: Math.max(2, Plasmoid.configuration.pollSeconds) * 1000
        running: true; repeat: true; triggeredOnStart: true
        onTriggered: root.pollLights()
    }
    Timer {
        interval: 60000
        running: Plasmoid.configuration.showScenes; repeat: true; triggeredOnStart: true
        onTriggered: root.pollScenes()
    }
    Timer {
        id: settle
        interval: 2700
        onTriggered: { root.pollLights(); root.pollScenes() }
    }

    Connections {
        target: Plasmoid.configuration
        function onRoomNameChanged() { root.roomId = ""; root.pollLights(); root.pollScenes() }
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
                text: (Plasmoid.configuration.title || "Licht").toUpperCase()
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
                text: root.dancing ? "♪  Caramelldansen  ♪   Stopp" : "♪  Caramelldansen  ♪"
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
