import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// WireGuard VPNs managed by NetworkManager. The bar icon lights up while a
// tunnel is active; clicking it opens a card listing every WireGuard profile
// with a Connect / Disconnect button. Right-click on the icon rescans.
BarWidget {
  id: root
  moduleName: "tighki.wireguard"

  // Runs one command with fixed argv (never through a shell) and reports its
  // exit code together with the collected stdout and stderr.
  component CommandProcess: Process {
    id: proc
    property bool exited: false
    property int code: 0
    property bool outDone: false
    property bool errDone: false
    property string outText: ""
    property string errText: ""
    property bool handled: false

    signal completed(int exitCode, string stdoutText, string stderrText)

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        proc.outText = text
        proc.outDone = true
        proc.finishIfReady()
      }
    }

    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        proc.errText = text
        proc.errDone = true
        proc.finishIfReady()
      }
    }

    onRunningChanged: {
      if (running) {
        proc.exited = false
        proc.handled = false
        proc.outDone = false
        proc.errDone = false
        proc.outText = ""
        proc.errText = ""
      }
    }

    onExited: function (exitCode) {
      proc.code = exitCode
      proc.exited = true
      proc.finishIfReady()
    }

    function finishIfReady() {
      if (proc.handled || !proc.exited || !proc.outDone || !proc.errDone) return
      proc.handled = true
      proc.completed(proc.code, proc.outText, proc.errText)
    }
  }

  property bool popupOpen: false
  property var connections: []
  property string scanError: ""
  property bool loaded: false
  property bool scanPending: false
  property string busyName: ""
  property string busyKind: ""
  property var errorMap: ({})

  readonly property int activeCount: {
    var n = 0
    for (var i = 0; i < connections.length; i++)
      if (connections[i].active) n++
    return n
  }
  readonly property int inactiveCount: connections.length - activeCount
  readonly property bool anyUp: activeCount > 0
  readonly property bool busy: busyName !== ""
  readonly property string activeNames: {
    var names = []
    for (var i = 0; i < connections.length; i++)
      if (connections[i].active) names.push(connections[i].name)
    return names.join(", ")
  }

  readonly property string tooltipText: {
    if (busy) return strings.t("tooltip.busy").arg(busyName)
    if (!loaded) return strings.t("title")
    if (connections.length === 0) return strings.t("tooltip.empty")
    if (anyUp) return strings.t("tooltip.up").arg(root.clamp(activeNames, 80))
    return strings.t("tooltip.down")
  }

  readonly property string iconText: {
    if (busy) return "󱆢"
    return anyUp ? "󰕥" : "󰒙"
  }

  readonly property string metaText: {
    if (connections.length === 0) return ""
    return strings.t("meta.counts").arg(activeCount).arg(inactiveCount)
  }

  // Popup palette, kept readable on themes whose muted tones sit close to the
  // popup background.
  readonly property color bg: Commons.Color.popups.background
  function relLum(c) {
    function ch(v) { return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b)
  }
  function contrast(a, b) {
    var la = relLum(a), lb = relLum(b)
    return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05)
  }
  function readable(c, on) {
    var up = contrast(Qt.rgba(1, 1, 1, 1), on) > contrast(Qt.rgba(0, 0, 0, 1), on)
    for (var i = 0; i < 8 && contrast(c, on) < 4.5; i++)
      c = up ? Qt.lighter(c, 1.2) : Qt.darker(c, 1.2)
    return c
  }
  readonly property color fg: readable(Commons.Color.popups.text, bg)
  readonly property color accent: readable(Commons.Color.accent, bg)
  readonly property color urgent: readable(Commons.Color.urgent, bg)
  readonly property color safeMuted: contrast(Commons.Color.muted, bg) >= 4.5
    ? Commons.Color.muted
    : Qt.tint(bg, Qt.rgba(fg.r, fg.g, fg.b, 0.7))
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  visible: true
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function close() { popupOpen = false }

  function open() {
    popupOpen = true
    refresh()
  }

  function toggle() {
    if (popupOpen) close()
    else open()
  }

  function clamp(value, n) {
    var s = String(value || "")
    return s.length > n ? s.slice(0, n - 1) + "…" : s
  }

  function firstLine(raw) {
    var lines = String(raw || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim()
      if (line !== "") return line
    }
    return ""
  }

  // nmcli terse output escapes ':' and '\' inside fields with a backslash.
  function splitTerse(line) {
    var fields = []
    var cur = ""
    for (var i = 0; i < line.length; i++) {
      var ch = line.charAt(i)
      if (ch === "\\" && i + 1 < line.length) {
        cur += line.charAt(i + 1)
        i++
      } else if (ch === ":") {
        fields.push(cur)
        cur = ""
      } else {
        cur += ch
      }
    }
    fields.push(cur)
    return fields
  }

  function parseConnections(raw) {
    var out = []
    var lines = String(raw || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i]
      if (!line) continue
      var fields = splitTerse(line)
      if (fields.length < 3) continue
      var name = fields[0]
      if (fields[1] !== "wireguard") continue
      if (name.length === 0 || name.length > 128) continue
      out.push({ name: name, active: fields[2] === "yes" })
    }
    return out
  }

  function applyScan(code, out, err) {
    if (code !== 0) {
      var msg = firstLine(err) || firstLine(out)
      root.scanError = msg !== "" ? root.clamp(msg, 160) : ("nmcli: exit code " + code)
    } else {
      root.scanError = ""
      root.connections = parseConnections(out)
    }
    root.loaded = true
  }

  function refresh() {
    if (scanProc.running) {
      root.scanPending = true
      return
    }
    scanProc.running = true
  }

  function setError(name, message) {
    var next = {}
    for (var k in root.errorMap) {
      if (k !== name && root.errorMap[k]) next[k] = root.errorMap[k]
    }
    if (message) next[name] = message
    root.errorMap = next
  }

  function toggleConnection(conn) {
    if (!conn || !conn.name || root.busy || actionProc.running) return
    var kind = conn.active ? "down" : "up"
    root.busyName = conn.name
    root.busyKind = kind
    root.setError(conn.name, "")
    actionProc.targetName = conn.name
    actionProc.kind = kind
    actionProc.command = ["/usr/bin/nmcli", "connection", kind, conn.name]
    actionProc.running = true
  }

  function finishAction(code, out, err) {
    var name = actionProc.targetName
    var kind = actionProc.kind
    root.busyName = ""
    root.busyKind = ""
    if (code === 0) {
      var next = []
      for (var i = 0; i < root.connections.length; i++) {
        var c = root.connections[i]
        next.push({
          name: c.name,
          active: c.name === name ? (kind === "up") : c.active
        })
      }
      root.connections = next
      root.setError(name, "")
    } else {
      var reason = root.clamp(root.firstLine(err) || root.firstLine(out) || ("exit code " + code), 200)
      root.setError(name, reason)
      if (root.bar) {
        root.bar.run("omarchy-notification-send --app-name WireGuard "
          + Util.shellQuote(strings.t("title")) + " "
          + Util.shellQuote(strings.t("notify.failed").arg(name).arg(reason)))
      }
    }
    root.refresh()
  }

  function rowState(conn) {
    if (root.busyName === conn.name)
      return root.busyKind === "up" ? "connecting" : "disconnecting"
    return conn.active ? "active" : "inactive"
  }

  function rowStateLabel(conn) {
    var st = rowState(conn)
    if (st === "connecting") return strings.t("connecting")
    if (st === "disconnecting") return strings.t("disconnecting")
    if (st === "active") return strings.t("connected")
    return strings.t("disconnected")
  }

  function rowError(conn) {
    return root.errorMap[conn.name] || ""
  }

  function findConnection(name) {
    for (var i = 0; i < root.connections.length; i++) {
      if (root.connections[i].name === name) return root.connections[i]
    }
    return null
  }

  IpcHandler {
    target: "tighki.wireguard"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
    function toggleProfile(name: string): void {
      var conn = root.findConnection(name)
      if (conn) root.toggleConnection(conn)
      else root.refresh()
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.iconText
    active: root.anyUp
    activeColor: Commons.Color.accent
    tooltipText: root.tooltipText
    onPressed: function (mouseButton) {
      if (mouseButton === Qt.RightButton) root.refresh()
      else root.toggle()
    }
  }

  CommandProcess {
    id: scanProc
    command: ["/usr/bin/nmcli", "-t", "-f", "NAME,TYPE,ACTIVE", "connection", "show"]
    onCompleted: function (code, out, err) {
      root.applyScan(code, out, err)
      if (root.scanPending) {
        root.scanPending = false
        root.refresh()
      }
    }
  }

  CommandProcess {
    id: actionProc
    property string targetName: ""
    property string kind: ""
    onCompleted: function (code, out, err) {
      root.finishAction(code, out, err)
    }
  }

  Timer {
    interval: 5000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: {
      if (root.bar && (root.bar.barHidden || root.bar.sessionLocked)) return
      root.refresh()
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(340))
    contentHeight: popup.fittedContentHeight(contentColumn.implicitHeight)

    Column {
      id: contentColumn
      width: parent.width
      spacing: Style.space(10)

      PanelHero {
        width: parent.width
        title: strings.t("title")
        meta: root.metaText
        foreground: root.fg
        fontFamily: root.fontFamily

        iconComponent: Component {
          Text {
            textFormat: Text.PlainText
            text: root.anyUp ? "󰕥" : "󰒙"
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }
        }

        trailingControl: Component {
          PanelActionButton {
            iconText: "󰑐"
            tooltipText: strings.t("refresh")
            foreground: root.fg
            fontFamily: root.fontFamily
            bordered: true
            onClicked: root.refresh()
          }
        }
      }

      PanelSeparator {
        foreground: root.fg
      }

      Text {
        visible: root.scanError !== ""
        width: parent.width
        textFormat: Text.PlainText
        text: strings.t("error.scan").arg(root.scanError)
        color: root.urgent
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.Wrap
      }

      Column {
        visible: root.loaded && root.connections.length === 0
        width: parent.width
        spacing: Style.space(4)

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.scanError !== "" ? strings.t("empty.unavailable") : strings.t("empty")
          color: root.safeMuted
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.italic: true
          wrapMode: Text.Wrap
        }

        Text {
          visible: root.scanError === ""
          width: parent.width
          textFormat: Text.PlainText
          text: strings.t("empty.hint")
          color: root.safeMuted
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
        }
      }

      Flickable {
        id: listFlick
        visible: root.connections.length > 0
        width: parent.width
        height: Math.min(connList.implicitHeight, Style.space(360))
        contentWidth: width
        contentHeight: connList.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height

        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: connList
          width: listFlick.width - (listFlick.interactive ? Style.space(12) : 0)
          spacing: Style.space(10)

          Repeater {
            model: root.connections

            delegate: Column {
              id: connRow
              required property var modelData
              readonly property var conn: modelData
              readonly property string rowState: root.rowState(conn)
              readonly property string errText: root.rowError(conn)
              width: connList.width
              spacing: Style.space(4)

              RowLayout {
                width: parent.width
                spacing: Style.space(8)

                Rectangle {
                  Layout.preferredWidth: 8
                  Layout.preferredHeight: 8
                  Layout.alignment: Qt.AlignVCenter
                  radius: 4
                  color: connRow.rowState === "active"
                    ? root.accent
                    : (connRow.rowState === "inactive" ? root.safeMuted : root.accent)
                  opacity: connRow.rowState === "connecting" || connRow.rowState === "disconnecting" ? 0.5 : 1
                }

                Column {
                  Layout.fillWidth: true
                  Layout.alignment: Qt.AlignVCenter
                  spacing: Style.space(1)

                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: connRow.conn.name
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                    elide: Text.ElideRight
                  }

                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: root.rowStateLabel(connRow.conn)
                    color: connRow.rowState === "active" ? root.accent : root.safeMuted
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }

                Button {
                  Layout.alignment: Qt.AlignVCenter
                  text: connRow.rowState === "connecting"
                    ? strings.t("connecting")
                    : (connRow.rowState === "disconnecting"
                      ? strings.t("disconnecting")
                      : (connRow.rowState === "active" ? strings.t("disconnect") : strings.t("connect")))
                  iconText: connRow.rowState === "active" ? "󰌙" : "󰌘"
                  foreground: root.fg
                  accent: connRow.rowState === "active" ? root.urgent : root.accent
                  fontFamily: root.fontFamily
                  bordered: true
                  enabled: !root.busy
                  opacity: enabled ? 1 : 0.5
                  onClicked: root.toggleConnection(connRow.conn)
                }
              }

              Text {
                visible: connRow.errText !== ""
                width: parent.width
                textFormat: Text.PlainText
                text: connRow.errText
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
              }
            }
          }
        }
      }
    }
  }
}
