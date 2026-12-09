import QtQuick
import Quickshell
import Quickshell.Services.Mpris
import qs.Ui
import qs.Commons

// Minimal now-playing widget: album art, previous, play/pause, next.
// Reads MPRIS directly so it does not depend on the stock media service.
BarWidget {
  id: root
  moduleName: "tighki.music-mini"

  readonly property var players: Mpris.players ? Mpris.players.values : []

  function hasMetadata(player) {
    return !!player && (!!player.trackTitle || !!player.trackArtist || !!player.trackArtUrl)
  }

  // Only players that actually look like music: a browser tab playing a video
  // exposes a title but no artist and no cover, and must not light the widget.
  function isMusic(player) {
    return hasMetadata(player) && (!!player.trackArtUrl || !!player.trackArtist)
  }

  // Prefer whatever is playing, then a paused track that has cover art.
  readonly property var player: {
    var list = players || []
    for (var i = 0; i < list.length; i++)
      if (list[i] && list[i].isPlaying && isMusic(list[i])) return list[i]
    for (var j = 0; j < list.length; j++)
      if (list[j] && isMusic(list[j]) && list[j].trackArtUrl) return list[j]
    for (var k = 0; k < list.length; k++)
      if (isMusic(list[k])) return list[k]
    return null
  }

  readonly property bool hasTrack: !!player
  readonly property bool playing: !!player && !!player.isPlaying
  readonly property string artUrl: player && player.trackArtUrl ? player.trackArtUrl : ""
  readonly property string tooltip: hasTrack
    ? (player.trackTitle || "") + (player.trackArtist ? (player.trackTitle ? " — " : "") + player.trackArtist : "")
    : ""

  visible: hasTrack && !vertical
  implicitWidth: visible ? row.implicitWidth + Style.space(8) : 0
  implicitHeight: barSize

  function playPause() {
    if (!player) return
    if (player.canTogglePlaying) player.togglePlaying()
    else if (player.isPlaying && player.canPause) player.pause()
    else if (player.canPlay) player.play()
  }

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(2)

    // Album art, cropped square to a small rounded thumbnail.
    Item {
      id: cover
      width: Style.bar.statusSlot
      height: width
      anchors.verticalCenter: parent.verticalCenter
      clip: true

      Rectangle {
        anchors.fill: parent
        radius: Style.space(3)
        color: "transparent"
        border.width: 1
        border.color: Qt.rgba(root.bar.barForeground.r, root.bar.barForeground.g, root.bar.barForeground.b, 0.18)
      }

      SizedImage {
        anchors.fill: parent
        anchors.margins: 1
        crop: true
        url: root.artUrl
        visible: root.artUrl !== ""
      }

      Text {
        anchors.centerIn: parent
        visible: root.artUrl === ""
        text: "󰝚"
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.bodySmall
        color: root.bar.barForeground
      }
    }

    Repeater {
      model: [
        {
          glyph: "󰒮",
          size: Style.bar.iconFont,
          enabled: !!root.player && root.player.canGoPrevious,
          action: "previous"
        },
        {
          glyph: root.playing ? "󰏤" : "󰐊",
          size: Style.bar.iconFont + 2,
          enabled: !!root.player
            && (root.player.canTogglePlaying || root.player.canPlay || root.player.canPause),
          action: "playPause"
        },
        {
          glyph: "󰒭",
          size: Style.bar.iconFont,
          enabled: !!root.player && root.player.canGoNext,
          action: "next"
        }
      ]

      delegate: Item {
        id: button
        required property var modelData

        readonly property bool hovered: pointer.containsMouse

        width: Style.bar.statusSlot
        height: Style.bar.iconSlot
        anchors.verticalCenter: parent.verticalCenter

        Rectangle {
          anchors.fill: parent
          radius: height / 2
          color: button.hovered && button.modelData.enabled
            ? Qt.rgba(root.bar.barForeground.r, root.bar.barForeground.g, root.bar.barForeground.b, 0.10)
            : "transparent"
        }

        Text {
          anchors.centerIn: parent
          text: button.modelData.glyph
          font.family: root.bar.fontFamily
          font.pixelSize: button.modelData.size
          color: root.bar.barForeground
          opacity: button.modelData.enabled ? 1.0 : 0.35
        }

        MouseArea {
          id: pointer
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: button.modelData.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
          onClicked: {
            if (!button.modelData.enabled || !root.player) return
            if (button.modelData.action === "previous") root.player.previous()
            else if (button.modelData.action === "next") root.player.next()
            else root.playPause()
          }
          onEntered: if (root.bar) root.bar.showTooltip(root, root.tooltip)
          onExited: if (root.bar) root.bar.hideTooltip(root)
        }
      }
    }
  }
}
