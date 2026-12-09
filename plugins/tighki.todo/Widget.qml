import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// A compact to-do list: a checklist icon with the number of open items in the
// bar, and a card with the list, checkboxes and an always-ready "Add a task"
// field. Tasks live in ~/.local/state/omarchy/todo.json.
BarWidget {
  id: root
  moduleName: "tighki.todo"

  property bool popupOpen: false
  property bool collapsed: false
  property var tasks: []
  property int nextId: 1

  readonly property int totalCount: tasks.length
  readonly property int doneCount: {
    var n = 0
    for (var i = 0; i < tasks.length; i++)
      if (tasks[i].done) n++
    return n
  }
  readonly property int openCount: totalCount - doneCount

  readonly property string storePath: Quickshell.env("HOME") + "/.local/state/omarchy/todo.json"

  visible: true
  implicitWidth: barRow.implicitWidth + Style.space(10)
  implicitHeight: barSize

  function close() {
    popupOpen = false
  }

  function load(raw) {
    var parsed = null
    try {
      parsed = JSON.parse(raw)
    } catch (e) {
      parsed = null
    }

    var list = parsed && Array.isArray(parsed.tasks) ? parsed.tasks : []
    var clean = []
    var maxId = 0

    for (var i = 0; i < list.length && clean.length < 500; i++) {
      var item = list[i]
      if (!item || typeof item.text !== "string") continue
      var text = item.text.trim()
      if (text === "") continue

      var id = Number(item.id)
      if (!isFinite(id) || id <= 0) id = maxId + 1
      if (id > maxId) maxId = id

      clean.push({
        id: id,
        text: text.substring(0, 200),
        done: item.done === true
      })
    }

    tasks = clean
    nextId = maxId + 1
  }

  function save() {
    store.setText(JSON.stringify({ version: 1, tasks: tasks }, null, 2) + "\n")
  }

  function addTask(value) {
    var text = (value || "").trim()
    if (text === "") return

    var next = tasks.slice()
    next.push({ id: nextId, text: text.substring(0, 200), done: false })
    tasks = next
    nextId = nextId + 1
    save()
  }

  function toggleTask(id) {
    var next = []
    for (var i = 0; i < tasks.length; i++) {
      var item = tasks[i]
      next.push({
        id: item.id,
        text: item.text,
        done: item.id === id ? !item.done : item.done
      })
    }
    tasks = next
    save()
  }

  function removeTask(id) {
    var next = []
    for (var i = 0; i < tasks.length; i++)
      if (tasks[i].id !== id) next.push(tasks[i])
    tasks = next
    save()
  }

  Row {
    id: barRow
    anchors.centerIn: parent
    spacing: Style.space(3)

    Text {
      anchors.verticalCenter: parent.verticalCenter
      text: "󰄲"
      color: root.bar.barForeground
      font.family: root.bar.fontFamily
      font.pixelSize: Style.bar.iconFont
    }

    Text {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.openCount > 0
      text: root.openCount
      color: root.bar.barForeground
      opacity: 0.8
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: root.popupOpen = !root.popupOpen
    onEntered: {
      if (!root.bar || root.popupOpen) return
      root.bar.showTooltip(root, root.totalCount > 0
        ? "To-do — " + root.openCount + " open"
        : "To-do")
    }
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  // A layer-shell panel rather than PopupCard: xdg-popups hang off the bar
  // surface and never get compositor keyboard focus on their own, so typed
  // text went nowhere. KeyboardPanel primes WlrKeyboardFocus.Exclusive on open
  // and settles on OnDemand, which is what an editable field needs.
  KeyboardPanel {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    focusTarget: addField
    padding: 0
    contentWidth: popup.fittedContentWidth(Style.space(300))
    // Column margins are not part of implicitHeight. Count them or the
    // card opens short and clips the add row.
    contentHeight: popup.fittedContentHeight(column.implicitHeight + Style.spacing.popupPadding * 2)

    // Keep the card readable over busy windows: the theme's popup fill can be
    // quite transparent, so push its alpha up without changing its colour.
    Rectangle {
      anchors.fill: parent
      radius: Math.max(0, Style.cornerRadius - 1)
      color: {
        var c = Commons.Color.popups.background
        return Qt.rgba(c.r, c.g, c.b, Math.max(0.94, c.a))
      }
    }

    Column {
      id: column
      anchors.fill: parent
      anchors.margins: Style.spacing.popupPadding
      spacing: Style.space(8)

      // Header: badge, title, completed counter, collapse button.
      Row {
        width: parent.width
        spacing: Style.space(8)

        BorderSurface {
          width: Style.space(30)
          height: width
          radius: width / 2
          color: Style.selectedFillFor(root.bar.barForeground, Commons.Color.accent)
          borderSpec: Border.controlSpec("normal", root.bar.barForeground, Commons.Color.accent)

          Text {
            anchors.centerIn: parent
            text: "󰄲"
            color: root.bar.barForeground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }

        Column {
          width: parent.width - Style.space(30) - chevron.width - parent.spacing * 2
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(1)

          Text {
            textFormat: Text.PlainText
            text: "To-do"
            color: root.bar.barForeground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          Text {
            textFormat: Text.PlainText
            text: root.doneCount + " of " + root.totalCount + " done"
            color: Qt.darker(root.bar.barForeground, 1.5)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        BorderSurface {
          id: chevron
          width: Style.space(26)
          height: width
          radius: width / 2
          anchors.verticalCenter: parent.verticalCenter
          color: chevronMouse.containsMouse
            ? Style.hoverFillFor(root.bar.barForeground, Commons.Color.accent)
            : Style.normalFillFor(root.bar.barForeground, Commons.Color.accent)
          borderSpec: Border.none()

          Text {
            anchors.centerIn: parent
            text: root.collapsed ? "󰅂" : "󰅀"
            color: root.bar.barForeground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.body
          }

          MouseArea {
            id: chevronMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.collapsed = !root.collapsed
          }
        }
      }

      Column {
        id: list
        width: parent.width
        spacing: Style.space(4)
        visible: !root.collapsed

        Repeater {
          model: root.tasks

          delegate: BorderSurface {
            id: taskRow
            required property var modelData

            readonly property bool done: !!modelData.done
            readonly property bool hovered: taskMouse.containsMouse

            width: list.width
            height: Style.space(34)
            radius: Style.space(8)
            color: taskRow.hovered
              ? Style.hoverFillFor(root.bar.barForeground, Commons.Color.accent)
              : Style.normalFillFor(root.bar.barForeground, Commons.Color.accent)
            borderSpec: Border.none()

            MouseArea {
              id: taskMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.toggleTask(taskRow.modelData.id)
            }

            Row {
              anchors.fill: parent
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(8)
              spacing: Style.space(8)

              BorderSurface {
                width: Style.space(18)
                height: width
                radius: Style.space(5)
                anchors.verticalCenter: parent.verticalCenter
                color: taskRow.done ? Commons.Color.accent : "transparent"
                borderSpec: Border.controlSpec(
                  taskRow.done ? "selected" : "normal",
                  root.bar.barForeground,
                  Commons.Color.accent)

                Text {
                  anchors.centerIn: parent
                  visible: taskRow.done
                  text: "󰄬"
                  color: Commons.Color.background
                  font.family: root.bar.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }

              Text {
                textFormat: Text.PlainText
                text: taskRow.modelData.text
                width: parent.width - Style.space(18) - deleteGlyph.width
                  - Style.space(8) * 3
                anchors.verticalCenter: parent.verticalCenter
                color: taskRow.done
                  ? Qt.darker(root.bar.barForeground, 1.7)
                  : root.bar.barForeground
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.body
                font.strikeout: taskRow.done
                elide: Text.ElideRight
              }

              Text {
                id: deleteGlyph
                anchors.verticalCenter: parent.verticalCenter
                text: "󰅖"
                visible: taskRow.hovered
                color: Qt.darker(root.bar.barForeground, 1.5)
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.bodySmall

                MouseArea {
                  anchors.fill: parent
                  anchors.margins: -Style.space(6)
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.removeTask(taskRow.modelData.id)
                }
              }
            }
          }
        }
      }

      // The add row doubles as the input: the placeholder is the field itself.
      BorderSurface {
        id: addRow
        visible: !root.collapsed
        width: parent.width
        height: Style.space(34)
        radius: Style.space(8)
        color: Style.normalFillFor(root.bar.barForeground, Commons.Color.accent)
        borderSpec: Border.none()

        MouseArea {
          anchors.fill: parent
          onClicked: addField.forceActiveFocus()
        }

        Row {
          anchors.fill: parent
          anchors.leftMargin: Style.space(10)
          anchors.rightMargin: Style.space(10)
          spacing: Style.space(8)

          Text {
            id: plusGlyph
            anchors.verticalCenter: parent.verticalCenter
            text: "󰐕"
            color: Qt.darker(root.bar.barForeground, 1.4)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          TextField {
            id: addField
            width: parent.width - plusGlyph.width - parent.spacing
            anchors.verticalCenter: parent.verticalCenter
            placeholderText: "Add a task"
            foreground: root.bar.barForeground
            background: null
            leftPadding: 0
            rightPadding: 0
            topPadding: 0
            bottomPadding: 0
            font.pixelSize: Style.font.body
            onAccepted: {
              root.addTask(text)
              text = ""
            }
            Keys.onEscapePressed: root.close()
          }
        }
      }
    }
  }

  FileView {
    id: store
    path: root.storePath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.load(text())
    onLoadFailed: root.load("")
    onFileChanged: reload()
  }
}
