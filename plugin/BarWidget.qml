import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.SystemTray
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Discord in the bar, in place of its own tray icon: a red count for mentions
// and unread DMs, a quiet dot for other unread messages, and the voice state.
//
// Discord tells the desktop about mentions only through its launcher badge,
// which nothing in Omarchy shows, and about everything else only by swapping
// its tray picture. bin/discord-watch reads both and prints what changed; the
// clicks and the menu still go to Discord's own tray item, which stays
// registered while the tray hides it.
BarWidget {
  id: root
  moduleName: "nitori.discord"

  readonly property string helper: Qt.resolvedUrl("bin/discord-watch").toString().replace(/^file:\/\//, "")
  readonly property var trayItem: {
    var items = SystemTray.items ? SystemTray.items.values : []
    for (var i = 0; i < items.length; i++)
      if (items[i] && String(items[i].id || "").indexOf("discord_status_icon") === 0) return items[i]
    return null
  }
  readonly property bool running: trayItem !== null
  readonly property bool vertical: bar ? bar.vertical : false

  // From the helper; reset whenever Discord goes away.
  property int count: 0
  property string icon: "plain"
  property bool menuOpen: false
  // For looking at a state with omarchy agent look: the helper stays off, so
  // it cannot overwrite count and icon with Discord's real ones.
  property bool preview: false
  // The unread dot, as a share of the icon size.
  property real dotScale: 0.5

  readonly property bool inVoice: icon === "connected" || icon === "speaking" || icon === "muted" || icon === "deafened"
  readonly property string countText: count > 99 ? "99+" : Commons.I18n.formatNumber(count, 0)

  visible: running
  implicitWidth: running ? layout.implicitWidth : 0
  implicitHeight: running ? layout.implicitHeight : 0

  onRunningChanged: if (!running) { count = 0; icon = "plain"; menuOpen = false }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function close() { menuOpen = false }

  // The helper prints {"count": n} and {"icon": "<state>"}; anything else,
  // or anything out of range, is dropped.
  function handleLine(line) {
    if (line.length > 256) return
    var message
    try { message = JSON.parse(line) } catch (e) { return }
    if (!message || typeof message !== "object") return
    if (typeof message.count === "number" && isFinite(message.count))
      count = Math.max(0, Math.min(9999, Math.floor(message.count)))
    if (["plain", "unread", "connected", "speaking", "muted", "deafened", "unknown"].indexOf(message.icon) !== -1)
      icon = message.icon
  }

  function glyph() {
    if (icon === "muted") return "\u{F036D}"      // md-microphone_off
    if (icon === "deafened") return "\u{F07CE}"   // md-headphones_off
    if (icon === "speaking") return "\u{F05CB}"   // md-account_voice
    if (icon === "connected") return "\u{F02CE}"  // md-headset
    return "\uF1FF"                               // fa-discord, the current logo
  }

  function tooltip() {
    if (menuOpen) return ""
    var parts = []
    if (count > 0) parts.push(strings.tn("tooltip.mentions", count).arg(Commons.I18n.formatNumber(count, 0)))
    if (icon === "muted") parts.push(strings.t("tooltip.muted"))
    else if (icon === "deafened") parts.push(strings.t("tooltip.deafened"))
    else if (inVoice) parts.push(strings.t("tooltip.voice"))
    else if (icon === "unread" && count === 0) parts.push(strings.t("tooltip.unread"))
    return parts.length ? strings.t("tooltip.with").arg(parts.join(" · ")) : strings.t("tooltip")
  }

  // The first checkbox in Discord's menu is Mute; it is only there in a call.
  function toggleMute() {
    var entries = menuOpener.children ? menuOpener.children.values : []
    for (var i = 0; i < entries.length; i++) {
      if (entries[i] && !entries[i].isSeparator && entries[i].buttonType !== QsMenuButtonType.None) {
        entries[i].triggered()
        return
      }
    }
  }

  function press(mouseButton) {
    if (!trayItem) return
    if (mouseButton === Qt.RightButton) menuOpen = !menuOpen
    else if (mouseButton === Qt.MiddleButton) { if (inVoice) toggleMute() }
    else { menuOpen = false; trayItem.activate() }
  }

  // Electron writes "&" in a menu label as a mnemonic underscore.
  function menuLabel(text) {
    return String(text || "").replace(/ _ /g, " & ").replace(/_(?=\w)/g, "").replace(/__/g, "_")
  }

  // ---- Helper ----------------------------------------------------------------

  Process {
    id: watch
    command: ["python3", "-I", root.helper]
    running: root.running && !root.preview
    stdout: SplitParser { onRead: data => root.handleLine(data) }
    onExited: if (root.running) restart.start()
  }

  // A helper that died (the bus restarted, say) comes back, but not in a loop.
  Timer {
    id: restart
    interval: 5000
    onTriggered: if (root.running && !root.preview && !watch.running) watch.running = true
  }

  QsMenuOpener {
    id: menuOpener
    menu: root.trayItem ? root.trayItem.menu : null
  }

  // ---- Bar -------------------------------------------------------------------

  Grid {
    id: layout
    anchors.centerIn: parent
    flow: root.vertical ? Grid.TopToBottom : Grid.LeftToRight
    columns: root.vertical ? 1 : 2
    rows: root.vertical ? 2 : 1
    horizontalItemAlignment: Grid.AlignHCenter
    verticalItemAlignment: Grid.AlignVCenter
    // The icon's slot has an icon's margin on each side; the pill tucks into it.
    spacing: -Style.space(4)

    // Mentions and DMs, in the theme's urgent colour.
    Item {
      id: pillSlot
      visible: root.count > 0
      implicitWidth: root.vertical ? button.implicitWidth : pill.width + Style.space(2)
      implicitHeight: root.vertical ? pill.height + Style.space(2) : button.implicitHeight

      Rectangle {
        id: pill
        anchors.centerIn: parent
        height: Math.round(Style.font.bodySmall * 1.3)
        width: Math.max(height, Math.round(countLabel.implicitWidth + Style.space(9)))
        radius: height / 2
        color: root.bar ? root.bar.urgent : Commons.Color.urgent

        Text {
          id: countLabel
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: root.countText
          color: "#ffffff"
          font.family: root.bar ? root.bar.fontFamily : Style.font.family
          font.pixelSize: Math.round(Style.font.bodySmall * 0.85)
          font.bold: true
        }
      }

      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        cursorShape: Qt.PointingHandCursor
        onPressed: function(mouse) { root.press(mouse.button) }
      }
    }

    BarIconButton {
      id: button
      bar: root.bar
      text: root.glyph()
      // Muted and deafened in the urgent colour, as Discord draws them red.
      active: root.icon === "muted" || root.icon === "deafened"
      tooltipText: root.tooltip()
      onPressed: function(mouseButton) { root.press(mouseButton) }

      // Something unread that is not a mention (only with Discord's "Enable
      // unread message badge" on). Discord's voice pictures replace this one,
      // so in a call it cannot be seen.
      Rectangle {
        visible: root.icon === "unread" && root.count === 0
        readonly property real d: Math.max(5, Math.round(Style.bar.iconSize * root.dotScale))
        width: d
        height: d
        radius: d / 2
        x: Math.round(parent.width / 2 + Style.bar.iconSize / 2 - d * 0.7)
        y: Math.round(parent.height / 2 - Style.bar.iconSize / 2 - d * 0.3)
        color: button.foreground
        border.width: Math.max(1, Math.round(d * 0.18))
        border.color: root.bar ? root.bar.background : Commons.Color.bar.background
      }
    }
  }

  // ---- Discord's menu --------------------------------------------------------

  PopupCard {
    id: menu
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.menuOpen
    padding: Style.space(8)
    contentWidth: menu.fittedContentWidth(Style.space(232))
    contentHeight: menu.fittedContentHeight(menuColumn.implicitHeight, Style.space(420))

    readonly property color foreground: root.bar ? root.bar.foreground : Commons.Color.popups.text

    Column {
      id: menuColumn
      width: parent.width
      spacing: 0

      Repeater {
        model: menuOpener.children

        delegate: Item {
          id: row
          required property var modelData
          required property int index

          readonly property string label: root.menuLabel(modelData.text)
          // Discord's first entry is its name, disabled, and hidden on Linux;
          // a separator heading the list would only add a gap.
          readonly property bool skipped: (index === 0 && !modelData.enabled && label === "Discord")
            || (modelData.isSeparator && index <= 1)

          visible: !skipped
          width: menuColumn.width
          implicitHeight: skipped ? 0 : modelData.isSeparator ? Style.space(11) : Style.space(30)
          opacity: modelData.enabled ? 1 : 0.45

          Rectangle {
            visible: row.modelData.isSeparator
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            height: 1
            color: Commons.Color.popups.border
            opacity: 0.45
          }

          Rectangle {
            visible: !row.modelData.isSeparator
            anchors.fill: parent
            radius: Math.max(2, Style.cornerRadius)
            color: rowMouse.containsMouse && row.modelData.enabled ? Style.hoverFillFor(menu.foreground, menu.foreground) : "transparent"
          }

          Text {
            visible: !row.modelData.isSeparator && row.modelData.buttonType !== QsMenuButtonType.None
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            width: Style.space(22)
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            text: row.modelData.checkState === Qt.Checked ? "" : ""
            color: menu.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            visible: !row.modelData.isSeparator
            anchors.verticalCenter: parent.verticalCenter
            anchors.left: parent.left
            anchors.leftMargin: Style.space(28)
            anchors.right: parent.right
            anchors.rightMargin: Style.space(10)
            textFormat: Text.PlainText
            text: row.label
            color: menu.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }

          MouseArea {
            id: rowMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: !row.modelData.isSeparator && row.modelData.enabled
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: {
              row.modelData.triggered()
              root.close()
            }
          }
        }
      }
    }
  }
}
