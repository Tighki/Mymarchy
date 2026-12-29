import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Virtual machines from Lima and Incus. The bar icon lights up when at least
// one machine is stopped; clicking it opens a card where each stopped VM has
// a Start button and each running VM has a Stop button. A "⋯" button expands
// quick actions for the row (shell, restart, copy command, logs, folder).
// Right-click on the bar icon rescans the backends.
BarWidget {
  id: root
  moduleName: "tighki.vms"

  // One long-running backend action (start/stop/restart) for a single VM.
  // The widget creates one of these per busy VM, so different machines can be
  // operated in parallel. The watchdog kills a wedged command after 3 minutes
  // and still reports a result so the row never stays stuck.
  component ActionProcess: Process {
    id: runner
    property var vm: null
    property string action: ""
    property string stderrText: ""
    property bool timedOut: false
    property bool finished: false
    property bool _exited: false
    property bool _streamDone: false
    property int _exitCode: 0

    signal finishedWith(int exitCode, string errorText, bool timedOut)

    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        runner.stderrText = text
        runner._streamDone = true
        runner._maybeFinish()
      }
    }

    onRunningChanged: {
      if (running) {
        finished = false
        timedOut = false
        _exited = false
        _streamDone = false
        stderrText = ""
        watchdog.restart()
      } else {
        watchdog.stop()
      }
    }

    onExited: function(exitCode) {
      runner._exitCode = exitCode
      runner._exited = true
      runner._maybeFinish()
    }

    function _maybeFinish() {
      if (finished || !_exited || !_streamDone) return
      finished = true
      watchdog.stop()
      finishedWith(_exitCode, stderrText, timedOut)
    }

    property Timer watchdog: Timer {
      interval: 180000
      repeat: false
      onTriggered: {
        if (runner.finished) return
        runner.timedOut = true
        runner.running = false
        runner._exited = true
        runner._streamDone = true
        runner._maybeFinish()
      }
    }
  }

  property bool popupOpen: false
  property var limaVms: []
  property var incusVms: []
  property var busyMap: ({})
  property var actionRunners: ({})
  property string expandedKey: ""
  property string noticeText: ""
  property string failedName: ""
  property string failedAction: ""
  property string failedReason: ""
  property string limactlPath: ""
  property string incusPath: ""
  property bool limactlChecked: false
  property bool incusChecked: false
  readonly property bool lookupDone: limactlChecked && incusChecked

  readonly property var vms: {
    var out = limaVms.concat(incusVms)
    out.sort(function(a, b) {
      if (a.backend !== b.backend) return a.backend.localeCompare(b.backend)
      return a.name.localeCompare(b.name)
    })
    return out
  }
  readonly property int runningCount: {
    var n = 0
    for (var i = 0; i < vms.length; i++)
      if (vms[i].status === "running") n++
    return n
  }
  readonly property int stoppedCount: {
    var n = 0
    for (var i = 0; i < vms.length; i++)
      if (vms[i].status === "stopped" || vms[i].status === "broken") n++
    return n
  }
  readonly property string tooltipText: {
    if (limactlChecked && incusChecked && limactlPath === "" && incusPath === "")
      return strings.t("tooltip.missing")
    if (vms.length === 0) return strings.t("tooltip.empty")
    return strings.t("tooltip.counts").arg(runningCount).arg(stoppedCount)
  }
  readonly property string emptyText: lookupDone && limactlPath === "" && incusPath === ""
    ? strings.t("empty.backends")
    : strings.t("empty")
  readonly property string failureMessage: {
    if (failedName === "") return ""
    var base = strings.t("error." + failedAction).arg(failedName)
    return failedReason !== "" ? base + ": " + failedReason : base
  }

  // Popup palette, kept readable on themes whose muted/urgent tones sit close
  // to the popup background.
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

  IpcHandler {
    target: "tighki.vms"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
  }

  function clamp(value, n) {
    var s = String(value || "")
    return s.length > n ? s.slice(0, n) + "…" : s
  }

  function shellQuote(value) {
    return "'" + String(value).replace(/'/g, "'\"'\"'") + "'"
  }

  // Backend names are passed as argv entries, never through a shell, but
  // reject anything that could still look like an option or odd whitespace.
  function validName(name) {
    return typeof name === "string" && /^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/.test(name)
  }

  function normalizeStatus(raw) {
    var s = String(raw || "").toLowerCase()
    if (s === "running") return "running"
    if (s === "stopped" || s === "shutoff" || s === "shut off") return "stopped"
    if (s === "starting" || s === "booting") return "starting"
    if (s === "stopping") return "stopping"
    if (s === "restarting") return "restarting"
    if (s === "broken") return "broken"
    return s === "" ? "unknown" : clamp(s, 20)
  }

  function formatMemory(bytes) {
    var n = Number(bytes)
    if (!isFinite(n) || n <= 0) return ""
    var gib = n / 1073741824
    if (gib >= 1) return (Math.round(gib * 10) / 10) + " GiB"
    return Math.round(n / 1048576) + " MiB"
  }

  function parseLima(raw) {
    var out = []
    var lines = String(raw || "").split("\n")
    for (var i = 0; i < lines.length && out.length < 100; i++) {
      var line = lines[i].trim()
      if (!line) continue
      var obj = null
      try { obj = JSON.parse(line) } catch (e) { continue }
      if (!obj || !validName(obj.name)) continue

      var parts = []
      if (obj.vmType) parts.push(clamp(obj.vmType, 16))
      if (obj.cpus) parts.push(String(Number(obj.cpus) || 0) + " vCPU")
      var mem = formatMemory(obj.memory)
      if (mem) parts.push(mem)

      var host = String(obj.hostname || "")
      var port = Number(obj.sshLocalPort) || 0
      var ssh = (obj.sshAddress && port > 0) ? String(obj.sshAddress) + ":" + String(port) : ""

      out.push({
        backend: "lima",
        name: obj.name,
        key: "lima:" + obj.name,
        status: normalizeStatus(obj.status),
        detail: parts.join(" · "),
        arch: obj.arch ? clamp(obj.arch, 24) : "",
        disk: formatMemory(obj.disk),
        ssh: ssh,
        sshConfigFile: typeof obj.sshConfigFile === "string" ? obj.sshConfigFile : "",
        hostname: validName(host) ? host : "",
        dir: typeof obj.dir === "string" ? obj.dir : ""
      })
    }
    return out
  }

  function parseIncus(raw) {
    var out = []
    var parsed = null
    try { parsed = JSON.parse(raw || "[]") } catch (e) { parsed = null }
    if (!Array.isArray(parsed)) return out

    for (var i = 0; i < parsed.length && out.length < 100; i++) {
      var obj = parsed[i]
      if (!obj || obj.type !== "virtual-machine" || !validName(obj.name)) continue

      var detail = obj.architecture ? clamp(obj.architecture, 24) : ""
      out.push({
        backend: "incus",
        name: obj.name,
        key: "incus:" + obj.name,
        status: normalizeStatus(obj.status),
        detail: detail,
        arch: "",
        disk: "",
        ssh: "",
        sshConfigFile: "",
        hostname: "",
        dir: ""
      })
    }
    return out
  }

  function busyAction(vm) {
    return vm ? (root.busyMap[vm.key] || "") : ""
  }

  function isBusy(vm) {
    return root.busyAction(vm) !== ""
  }

  function setBusy(key, action) {
    var next = {}
    for (var k in root.busyMap) {
      if (k !== key && root.busyMap[k]) next[k] = root.busyMap[k]
    }
    if (action) next[key] = action
    root.busyMap = next
  }

  function rowState(vm) {
    var busy = busyAction(vm)
    if (busy === "stop") return "stopping"
    if (busy === "restart") return "restarting"
    if (busy === "start") return "starting"
    if (vm.status === "running") return "running"
    return vm.status
  }

  function detailLabel(vm) {
    var backend = vm.backend === "lima" ? "Lima" : "Incus"
    return vm.detail ? backend + " · " + vm.detail : backend
  }

  function infoLabel(vm) {
    var parts = []
    if (vm.disk) parts.push(vm.disk)
    if (vm.ssh) parts.push("SSH " + vm.ssh)
    return parts.join(" · ")
  }

  function statusLabel(vm) {
    var st = rowState(vm)
    if (st === "running") return strings.t("running")
    if (st === "stopped") return strings.t("stopped")
    if (st === "broken") return strings.t("broken")
    if (st === "starting") return strings.t("starting")
    if (st === "stopping") return strings.t("stopping")
    if (st === "restarting") return strings.t("restarting")
    return clamp(st, 20)
  }

  function copyCommand(vm) {
    if (!vm) return ""
    if (vm.backend === "lima") {
      if (vm.sshConfigFile !== "" && vm.hostname !== "")
        return "ssh -F " + shellQuote(vm.sshConfigFile) + " " + vm.hostname
      return validName(vm.name) ? "limactl shell " + vm.name : ""
    }
    if (vm.backend === "incus" && validName(vm.name))
      return "incus exec " + vm.name + " -- sh"
    return ""
  }

  function actionsFor(vm) {
    if (!vm) return []
    var out = []
    var st = rowState(vm)
    if (st === "running") {
      out.push({ id: "shell", label: strings.t("action.shell"), enabled: true })
      out.push({ id: "restart", label: strings.t("action.restart"), enabled: !isBusy(vm) })
    }
    if (copyCommand(vm) !== "")
      out.push({ id: "copy", label: strings.t("action.copy"), enabled: true })
    out.push({ id: "logs", label: strings.t("action.logs"), enabled: true })
    if (vm.backend === "lima" && vm.dir !== "")
      out.push({ id: "folder", label: strings.t("action.folder"), enabled: true })
    return out
  }

  function refresh() {
    if (!root.lookupDone) return
    if (root.limactlPath !== "" && !limaProc.running) limaProc.running = true
    if (root.incusPath !== "" && !incusProc.running) incusProc.running = true
  }

  function afterLookup() {
    if (root.lookupDone) root.refresh()
  }

  function actionCommand(vm, action) {
    if (!vm || !validName(vm.name)) return []
    if (vm.backend === "lima") {
      if (root.limactlPath === "") return []
      if (action === "start") return [root.limactlPath, "start", "--tty=false", vm.name]
      if (action === "stop") return [root.limactlPath, "stop", vm.name]
      if (action === "restart") return [root.limactlPath, "restart", vm.name]
    } else if (vm.backend === "incus") {
      if (root.incusPath === "") return []
      if (action === "start" || action === "stop" || action === "restart")
        return [root.incusPath, action, vm.name]
    }
    return []
  }

  function cleanError(raw) {
    var lines = String(raw || "").split("\n")
    var last = ""
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim()
      if (!line) continue
      if (line.indexOf("treating lima version") >= 0) continue
      last = line
    }
    return clamp(last, 180)
  }

  function notify(summary, body, critical) {
    var args = ["/usr/bin/notify-send", "-a", strings.t("title")]
    if (critical) args = args.concat(["-u", "critical"])
    args.push(summary)
    if (body) args.push(body)
    Quickshell.execDetached(args)
  }

  function actionVM(vm, action) {
    if (!vm || actionRunners[vm.key] || busyAction(vm) !== "") return
    if (action !== "start" && action !== "stop" && action !== "restart") return
    var cmd = actionCommand(vm, action)
    if (cmd.length === 0) return

    failedName = ""
    failedAction = ""
    failedReason = ""

    var runner = actionRunnerComponent.createObject(root)
    runner.vm = vm
    runner.action = action
    runner.command = cmd
    runner.finishedWith.connect(function(code, err, hitTimeout) {
      root.finishAction(runner, code, err, hitTimeout)
    })
    root.actionRunners[vm.key] = runner
    root.setBusy(vm.key, action)
    runner.running = true
  }

  function finishAction(runner, code, err, hitTimeout) {
    var vm = runner.vm || null
    var key = vm ? vm.key : ""
    var action = runner.action || ""
    if (key !== "" && root.actionRunners[key] === runner) {
      delete root.actionRunners[key]
      root.setBusy(key, "")
    }

    var name = vm ? vm.name : ""
    var reason = hitTimeout ? strings.t("error.timeout") : cleanError(err)
    if (reason === "" && code !== 0) reason = strings.t("error.exitCode").arg(code)

    if (hitTimeout || code !== 0) {
      root.failedName = name
      root.failedAction = action
      root.failedReason = reason
      errorTimer.restart()
      root.notify(strings.t("error." + action).arg(name), reason, true)
    } else {
      root.notify(strings.t("done." + action).arg(name), "", false)
    }
    postActionRefresh.restart()
    root.refresh()
    Qt.callLater(function() { runner.destroy() })
  }

  function startVM(vm) { actionVM(vm, "start") }
  function stopVM(vm) { actionVM(vm, "stop") }

  function runQuickAction(vm, id) {
    if (!vm) return
    if (id === "shell") {
      var st = rowState(vm)
      if (st !== "running") return
      if (vm.backend === "lima" && root.limactlPath !== "")
        Quickshell.execDetached(["/usr/bin/omarchy-launch-terminal", "--", root.limactlPath, "shell", vm.name])
      else if (vm.backend === "incus" && root.incusPath !== "")
        Quickshell.execDetached(["/usr/bin/omarchy-launch-terminal", "--", root.incusPath, "exec", vm.name, "--", "sh"])
    } else if (id === "restart") {
      actionVM(vm, "restart")
    } else if (id === "copy") {
      var cmd = copyCommand(vm)
      if (cmd === "") return
      Quickshell.execDetached(["/usr/bin/wl-copy", cmd])
      root.noticeText = strings.t("copied").arg(cmd)
      noticeTimer.restart()
    } else if (id === "folder") {
      if (vm.dir !== "") Quickshell.execDetached(["/usr/bin/xdg-open", vm.dir])
    } else if (id === "logs") {
      openLogs(vm)
    }
  }

  function openLogs(vm) {
    if (vm.backend === "lima" && vm.dir !== "") {
      Quickshell.execDetached(["/usr/bin/omarchy-launch-tui", "--title=" + vm.name + " log",
                               "/usr/bin/tail", "-n", "200", "-F", vm.dir + "/serial.log"])
    } else if (vm.backend === "incus" && root.incusPath !== "" && validName(vm.name)) {
      // The log is printed in a terminal and held open so it can be read.
      Quickshell.execDetached(["/usr/bin/omarchy-launch-tui", "--title=" + vm.name + " log",
                               "/usr/bin/bash", "-c",
                               'out=$("$1" info --show-log "$2" 2>&1); printf "%s\\n\\n%s\\n" "$out" "$3"; read -r _',
                               "_", root.incusPath, vm.name, strings.t("log.closeHint")])
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰒋"
    active: root.stoppedCount > 0
    tooltipText: root.tooltipText
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.refresh()
      else root.toggle()
    }
  }

  // Scanning happens on plugin start, every 30 s in the background, while the
  // popup is open (5 s), and after an action.
  readonly property string limaScanScript: "/usr/bin/timeout -s KILL 5 " + shellQuote(root.limactlPath) + " list --json 2>/dev/null | /usr/bin/head -c 1048576"
  readonly property string incusScanScript: "/usr/bin/timeout -s KILL 8 " + shellQuote(root.incusPath) + " list --format json 2>/dev/null | /usr/bin/head -c 1048576"

  Process {
    id: lookupLimactl
    command: ["/usr/bin/bash", "-c", "command -v limactl 2>/dev/null"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var p = String(text || "").trim().split("\n")[0] || ""
        root.limactlPath = p.charAt(0) === "/" ? p : ""
        root.limactlChecked = true
        root.afterLookup()
      }
    }
  }

  Process {
    id: lookupIncus
    command: ["/usr/bin/bash", "-c", "command -v incus 2>/dev/null"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var p = String(text || "").trim().split("\n")[0] || ""
        root.incusPath = p.charAt(0) === "/" ? p : ""
        root.incusChecked = true
        root.afterLookup()
      }
    }
  }

  Process {
    id: limaProc
    command: ["/usr/bin/bash", "-c", root.limaScanScript]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.limaVms = root.parseLima(text)
    }
  }

  Process {
    id: incusProc
    command: ["/usr/bin/bash", "-c", root.incusScanScript]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.incusVms = root.parseIncus(text)
    }
  }

  Timer {
    interval: 5000
    repeat: true
    running: root.popupOpen
    onTriggered: root.refresh()
  }

  Timer {
    interval: 30000
    repeat: true
    running: root.lookupDone && !root.popupOpen
    onTriggered: root.refresh()
  }

  Timer {
    id: postActionRefresh
    interval: 1500
    onTriggered: root.refresh()
  }

  Timer {
    id: errorTimer
    interval: 6000
    onTriggered: {
      root.failedName = ""
      root.failedAction = ""
      root.failedReason = ""
    }
  }

  Timer {
    id: noticeTimer
    interval: 4000
    onTriggered: root.noticeText = ""
  }

  Component {
    id: actionRunnerComponent
    ActionProcess {}
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(360))
    contentHeight: popup.fittedContentHeight(contentColumn.implicitHeight)

    Column {
      id: contentColumn
      width: parent.width
      spacing: Style.space(10)

      PanelHero {
        width: parent.width
        title: strings.t("title")
        meta: root.vms.length === 0 ? "" : strings.t("meta").arg(root.runningCount).arg(root.stoppedCount)
        foreground: root.fg
        fontFamily: root.fontFamily

        iconComponent: Component {
          Text {
            textFormat: Text.PlainText
            text: "󰒋"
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
        visible: root.vms.length === 0
        width: parent.width
        textFormat: Text.PlainText
        text: root.emptyText
        color: root.safeMuted
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.italic: true
      }

      Flickable {
        id: vmFlick
        visible: root.vms.length > 0
        width: parent.width
        height: Math.min(vmList.implicitHeight, Style.space(380))
        contentWidth: width
        contentHeight: vmList.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height

        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: vmList
          width: vmFlick.width - (vmFlick.interactive ? Style.space(12) : 0)
          spacing: Style.space(8)

          Repeater {
            model: root.vms

            delegate: Column {
              id: vmRow
              required property var modelData
              readonly property var vm: modelData
              width: vmList.width
              spacing: Style.space(6)

              readonly property string rowState: root.rowState(vm)

              RowLayout {
                width: parent.width
                spacing: Style.space(8)

                Rectangle {
                  Layout.preferredWidth: 8
                  Layout.preferredHeight: 8
                  Layout.alignment: Qt.AlignVCenter
                  radius: 4
                  color: vmRow.rowState === "running" ? root.accent : root.urgent
                }

                Column {
                  Layout.fillWidth: true
                  Layout.alignment: Qt.AlignVCenter
                  spacing: Style.space(1)

                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: vmRow.vm.name
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                    elide: Text.ElideRight
                  }

                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: root.detailLabel(vmRow.vm)
                    color: root.safeMuted
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }

                  Text {
                    visible: text !== ""
                    width: parent.width
                    textFormat: Text.PlainText
                    text: root.infoLabel(vmRow.vm)
                    color: root.safeMuted
                    opacity: 0.85
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }

                Button {
                  visible: vmRow.rowState !== "running" && vmRow.rowState !== "starting"
                    && vmRow.rowState !== "stopping" && vmRow.rowState !== "restarting"
                  Layout.alignment: Qt.AlignVCenter
                  text: strings.t("start")
                  iconText: "󰐍"
                  foreground: root.fg
                  accent: root.accent
                  fontFamily: root.fontFamily
                  bordered: true
                  enabled: !root.isBusy(vmRow.vm)
                  opacity: enabled ? 1 : 0.5
                  onClicked: root.startVM(vmRow.vm)
                }

                Button {
                  visible: vmRow.rowState === "running"
                  Layout.alignment: Qt.AlignVCenter
                  text: strings.t("stop")
                  iconText: "󰙦"
                  foreground: root.fg
                  accent: root.urgent
                  fontFamily: root.fontFamily
                  bordered: true
                  enabled: !root.isBusy(vmRow.vm)
                  opacity: enabled ? 1 : 0.5
                  onClicked: root.stopVM(vmRow.vm)
                }

                Button {
                  Layout.alignment: Qt.AlignVCenter
                  text: "⋯"
                  tooltipText: strings.t("more")
                  active: root.expandedKey === vmRow.vm.key
                  foreground: root.fg
                  accent: root.accent
                  fontFamily: root.fontFamily
                  bordered: true
                  horizontalPadding: Style.space(10)
                  onClicked: root.expandedKey = root.expandedKey === vmRow.vm.key ? "" : vmRow.vm.key
                }
              }

              Flow {
                visible: root.expandedKey === vmRow.vm.key
                width: parent.width
                spacing: Style.space(6)

                Repeater {
                  model: root.actionsFor(vmRow.vm)

                  delegate: Button {
                    required property var modelData
                    text: modelData.label
                    foreground: root.fg
                    accent: root.accent
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    horizontalPadding: Style.space(8)
                    verticalPadding: Style.space(4)
                    bordered: true
                    enabled: modelData.enabled
                    opacity: enabled ? 1 : 0.5
                    onClicked: root.runQuickAction(vmRow.vm, modelData.id)
                  }
                }
              }
            }
          }
        }
      }

      Text {
        visible: root.noticeText !== ""
        width: parent.width
        textFormat: Text.PlainText
        text: root.noticeText
        color: root.safeMuted
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.WrapAnywhere
      }

      Text {
        visible: root.failureMessage !== ""
        width: parent.width
        textFormat: Text.PlainText
        text: root.failureMessage
        color: root.urgent
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.WordWrap
      }
    }
  }

  Component.onCompleted: {
    lookupLimactl.running = true
    lookupIncus.running = true
  }
}
