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

    property var messages: []
    property int index: -1
    property string current: ""
    property bool firstLoad: true

    preferredRepresentation: fullRepresentation
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground

    Layout.minimumWidth: 200
    Layout.minimumHeight: column.implicitHeight + 36
    Layout.preferredWidth: 1200
    Layout.preferredHeight: column.implicitHeight + 36

    // Shell-quote the configured path, letting a leading ~ expand to $HOME.
    function shellPath() {
        var p = (Plasmoid.configuration.filePath || "~/Documents/ember-words.txt").trim()
        var quote = function (s) { return "'" + s.replace(/'/g, "'\\''") + "'" }
        if (p === "~") return '"$HOME"'
        if (p.indexOf("~/") === 0) return '"$HOME"/' + quote(p.substring(2))
        return quote(p)
    }

    function parse(stdout) {
        var out = []
        var lines = stdout.split("\n")
        for (var i = 0; i < lines.length; i++) {
            var l = lines[i].trim()
            if (l === "" || l.charAt(0) === "#") continue
            out.push(l.replace(/\\n/g, "\n"))
        }
        return out
    }

    function advance() {
        var n = messages.length
        if (n === 0) {
            current = "No messages found in\n" + Plasmoid.configuration.filePath
            return
        }
        if (n === 1) { index = 0 }
        else if (Plasmoid.configuration.shuffle) {
            var r
            do { r = Math.floor(Math.random() * n) } while (r === index)
            index = r
        } else {
            index = (index + 1) % n
        }
        current = messages[index]
    }

    // Balanced wrapping: if the message needs more than one line, shrink the
    // text width until the lines are roughly equal instead of leaving a
    // single orphan word on the last line.
    function fit() {
        var avail = Math.max(100, column.width - 8)
        body.width = 100000                      // natural width, only explicit \n break
        var natural = body.contentWidth
        if (natural <= avail) { body.width = avail; return }
        body.width = avail
        var n = body.lineCount
        var lo = Math.max(natural / n, avail * 0.45), hi = avail
        for (var i = 0; i < 8; i++) {
            var mid = (lo + hi) / 2
            body.width = mid
            if (body.lineCount > n) lo = mid; else hi = mid
        }
        body.width = Math.ceil(hi) + 2
    }

    function reload() {
        reader.connectSource("cat -- " + shellPath() + " 2>/dev/null")
    }

    P5Support.DataSource {
        id: reader
        engine: "executable"
        connectedSources: []
        onNewData: (sourceName, data) => {
            disconnectSource(sourceName)
            var fresh = root.parse(data["stdout"] || "")
            // Keep position stable if the list didn't change; restart if it did.
            if (JSON.stringify(fresh) !== JSON.stringify(root.messages)) {
                root.messages = fresh
                if (root.index >= fresh.length) root.index = -1
            }
            if (root.firstLoad) {
                root.firstLoad = false
                root.advance()
                root.fit()
                body.opacity = 1
            } else {
                swap.start()
            }
        }
    }

    SequentialAnimation {
        id: swap
        NumberAnimation { target: body; property: "opacity"; to: 0; duration: Plasmoid.configuration.fadeMs; easing.type: Easing.InOutQuad }
        ScriptAction { script: { root.advance(); root.fit() } }
        NumberAnimation { target: body; property: "opacity"; to: 1; duration: Plasmoid.configuration.fadeMs; easing.type: Easing.InOutQuad }
    }

    Timer {
        interval: Math.max(3, Plasmoid.configuration.interval) * 1000
        running: true; repeat: true
        onTriggered: root.reload()
    }

    // Re-read right away when the path changes in the settings dialog.
    Connections {
        target: Plasmoid.configuration
        function onFilePathChanged() { root.firstLoad = true; root.messages = []; root.index = -1; root.reload() }
    }

    Component.onCompleted: reload()

    Rectangle {
        id: backdrop
        anchors.fill: column
        anchors.margins: -18
        radius: 14
        color: "#000000"
        opacity: body.opacity * 0.55
        border.width: 1
        border.color: "#40D15C40"
        visible: root.messages.length > 0
    }

    Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 18
        spacing: 22
        onWidthChanged: root.fit()

        Rectangle {
            width: 64; height: 2
            color: root.ash
            anchors.horizontalCenter: parent.horizontalCenter
            opacity: 0.8
        }

        Text {
            id: body
            text: root.current
            opacity: 0
            color: root.ember
            font.family: "Cinzel"
            font.weight: Font.Normal
            font.pointSize: Plasmoid.configuration.fontSize
            font.letterSpacing: 2
            lineHeight: 1.25
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
            x: (parent.width - width) / 2
            style: Text.Raised
            styleColor: "#CC000000"
            renderType: Text.NativeRendering
            onFontChanged: root.fit()
        }
    }
}
