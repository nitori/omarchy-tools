import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// jbtools: JetBrains IDEs in the bar. A Tools tab installs, updates, launches
// and removes IDEs and shows which are running; a Projects tab reopens what
// they had open last; a Settings tab sets JVM options and frees the space old
// versions left behind.
//
// All the work happens in the `jbtools` helper beside this file (bin/jbtools),
// which reports as JSON on stdout: one object for `list` and `projects`, one
// event per line for an install. This panel only starts it and draws what it
// says.
Panel {
  id: root
  moduleName: "nitori.jbtools"
  ipcTarget: "jbtools"
  // Answered below, so `page` can sit beside open, close and toggle.
  manageIpc: false

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string helper: Qt.resolvedUrl("bin/jbtools").toString().replace(/^file:\/\//, "")
  readonly property string homeDir: Quickshell.env("HOME") || ""

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // ---- State -----------------------------------------------------------------

  property string tab: "tools"          // "tools" | "projects" | "settings"
  readonly property var tabs: ["tools", "projects", "settings"]
  property var ides: []
  property var projects: []
  property string listError: ""
  property bool loaded: false
  property double nowMs: Date.now()

  // The one install or removal in flight.
  property string jobId: ""
  property string jobKind: ""           // "install" | "remove"
  property string jobPhase: ""          // "" | "download" | "verify" | "unpack"
  property real jobDone: 0
  property real jobTotal: 0
  property bool jobCancelled: false
  property string jobError: ""

  // Removing takes a second click on the same button.
  property string confirmRemoveId: ""

  // Settings tab: JVM options per scope ("default" and each installed IDE),
  // and what old versions left on disk.
  property var vmScopes: []
  property real cleanReclaimable: 0
  property real cleanKept: 0
  property bool cleanLoaded: false
  property bool confirmClean: false
  property string settingsError: ""
  property string settingsHover: ""

  property int rowIndex: 0
  property bool cursorActive: false

  readonly property int rowCount: tab === "tools" ? ides.length : tab === "projects" ? projects.length : 0
  readonly property real jobFraction: jobTotal > 0 ? Math.max(0, Math.min(1, jobDone / jobTotal)) : 0
  readonly property int installedCount: ides.filter(function(i) { return i.installed !== "" }).length
  readonly property int updateCount: ides.filter(function(i) { return i.update }).length
  readonly property int runningCount: ides.filter(function(i) { return i.running }).length

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Helper output ---------------------------------------------------------

  // Everything the helper prints is treated as untrusted: bounded, coerced,
  // and only ever shown as plain text.
  function clean(value, max) {
    return String(value === undefined || value === null ? "" : value).slice(0, max || 80)
  }

  function applyList(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) {}
    if (!data || !Array.isArray(data.ides)) {
      if (!root.loaded) root.listError = strings.t("error.helper")
      return
    }
    var rows = data.ides.slice(0, 32).map(function(ide) {
      return {
        id: clean(ide.id, 32),
        name: clean(ide.name, 48),
        installed: clean(ide.installed, 40),
        latest: clean(ide.latest, 40),
        size: Math.max(0, Number(ide.size) || 0),
        update: ide.update === true,
        running: ide.running === true
      }
    }).filter(function(ide) { return /^[a-z]+$/.test(ide.id) })
    // Installed IDEs first; the helper's order otherwise.
    var installed = rows.filter(function(ide) { return ide.installed !== "" })
    var others = rows.filter(function(ide) { return ide.installed === "" })
    root.ides = installed.concat(others)
    root.listError = data.error ? clean(data.error, 200) : ""
    root.loaded = true
    root.rowIndex = Math.max(0, Math.min(root.rowIndex, root.rowCount - 1))
  }

  function applyProjects(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) {}
    if (!data || !Array.isArray(data.projects)) return
    root.projects = data.projects.slice(0, 60).map(function(project) {
      return {
        path: clean(project.path, 1024),
        name: clean(project.name, 80),
        ide: clean(project.ide, 32),
        ideName: clean(project.ideName, 48),
        opened: Math.max(0, Number(project.opened) || 0)
      }
    }).filter(function(project) { return project.path.charAt(0) === "/" && /^[a-z]+$/.test(project.ide) })
    root.rowIndex = Math.max(0, Math.min(root.rowIndex, root.rowCount - 1))
  }

  function applyVmOptions(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) {}
    if (!data || !Array.isArray(data.scopes)) return
    root.vmScopes = data.scopes.slice(0, 33).map(function(scope) {
      return {
        id: clean(scope.id, 32),
        name: clean(scope.name, 48),
        heap: clean(scope.heap, 12).toLowerCase(),
        count: Math.max(0, Math.min(999, Number(scope.count) || 0)),
        state: clean(scope.state, 16)
      }
    }).filter(function(scope) { return /^[a-z]+$/.test(scope.id) })
  }

  function applyCleanReport(text) {
    var data = null
    try { data = JSON.parse(text) } catch (e) {}
    if (!data || typeof data !== "object") return
    root.cleanReclaimable = Math.max(0, Number(data.reclaimable) || 0)
    root.cleanKept = Math.max(0, Number(data.kept) || 0)
    root.cleanLoaded = true
  }

  function refreshSettings() {
    if (!vmProc.running) vmProc.running = true
    if (!cleanReportProc.running) cleanReportProc.running = true
  }

  // One settings change at a time: a heap size, an editor, a cleanup.
  function runSettings(args) {
    if (settingsProc.running) return
    root.settingsError = ""
    root.confirmClean = false
    settingsProc.command = [root.helper].concat(args)
    settingsProc.running = true
  }

  function setHeap(scope, size) { runSettings(["vmoptions", "heap", scope, size]) }
  function editOptions(scope) { runSettings(["vmoptions", "edit", scope]); root.close() }

  function cleanUp() {
    if (root.cleanReclaimable <= 0 || settingsProc.running) return
    if (!root.confirmClean) {
      root.confirmClean = true
      return
    }
    runSettings(["clean"])
  }

  // "4096m" and "4g" are the same choice.
  function heapChoice(heap) {
    if (heap === "") return "none"
    var match = /^(\d+)m$/.exec(heap)
    if (match && Number(match[1]) % 1024 === 0) return (Number(match[1]) / 1024) + "g"
    return heap
  }

  function heapOptions(isDefault) {
    var sizes = [2, 4, 8, 16].map(function(gb) {
      return { value: gb + "g", label: strings.t("size.gb").arg(Commons.I18n.formatNumber(gb, 0)) }
    })
    return [{ value: "none", label: strings.t(isDefault ? "heap.builtin" : "heap.inherit") }].concat(sizes)
  }

  function scopeCaption(scope) {
    var parts = []
    var choice = heapChoice(scope.heap)
    if (choice !== "none" && ["2g", "4g", "8g", "16g"].indexOf(choice) < 0) parts.push("-Xmx" + scope.heap)
    var others = scope.count - (scope.heap !== "" ? 1 : 0)
    if (others > 0) parts.push(strings.tn("options.more", others).arg(Commons.I18n.formatNumber(others, 0)))
    if (scope.state === "pending") parts.push(strings.t("options.pending"))
    return parts.join(" · ")
  }

  function handleJobLine(line) {
    var event = null
    try { event = JSON.parse(line) } catch (e) {}
    if (!event || typeof event !== "object") return
    if (event.event === "progress") {
      root.jobPhase = clean(event.phase, 16)
      root.jobDone = Math.max(0, Number(event.done) || 0)
      root.jobTotal = Math.max(0, Number(event.total) || 0)
    } else if (event.event === "phase") {
      root.jobPhase = clean(event.phase, 16)
      root.jobDone = 0
      root.jobTotal = 0
    } else if (event.event === "error") {
      root.jobError = clean(event.message, 200)
    }
  }

  // ---- Actions ---------------------------------------------------------------

  // Offline reads the installed IDEs and the last feed the helper cached;
  // online asks JetBrains for the current versions.
  function refresh(offline) {
    if (!listProc.running) {
      listProc.command = offline ? [root.helper, "list", "--offline"] : [root.helper, "list"]
      listProc.running = true
    }
    if (!projectsProc.running) projectsProc.running = true
  }

  // Only what is installed and running: no network, no project files.
  function refreshRunning() {
    if (listProc.running) return
    listProc.command = [root.helper, "list", "--offline"]
    listProc.running = true
  }

  function startJob(kind, id) {
    if (root.jobId !== "" || jobProc.running) return
    root.jobId = id
    root.jobKind = kind
    root.jobPhase = ""
    root.jobDone = 0
    root.jobTotal = 0
    root.jobCancelled = false
    root.jobError = ""
    root.confirmRemoveId = ""
    jobProc.command = [root.helper, kind, id]
    jobProc.running = true
  }

  function install(id) { startJob("install", id) }

  function remove(id) {
    if (root.jobId !== "") return
    if (root.confirmRemoveId !== id) {
      root.confirmRemoveId = id
      return
    }
    startJob("remove", id)
  }

  function cancelJob() {
    if (!jobProc.running) return
    root.jobCancelled = true
    jobProc.running = false
  }

  function launch(id) {
    Quickshell.execDetached([root.helper, "launch", id])
    root.close()
  }

  function openProject(project) {
    Quickshell.execDetached([root.helper, "open", project.ide, project.path])
    root.close()
  }

  // What a click or Enter does to a row.
  function activate(index) {
    if (root.tab === "projects") {
      if (index >= 0 && index < root.projects.length) openProject(root.projects[index])
      return
    }
    var ide = root.ides[index]
    if (!ide || root.jobId === ide.id) return
    if (ide.installed !== "") launch(ide.id)
    else install(ide.id)
  }

  function setTab(name) {
    if (root.tab === name) return
    root.tab = name
    root.rowIndex = 0
    root.cursorActive = false
    root.confirmRemoveId = ""
    root.confirmClean = false
    flick.contentY = 0
    if (name === "settings") refreshSettings()
  }

  function moveCursor(dx, dy) {
    if (dx !== 0) {
      var next = (root.tabs.indexOf(root.tab) + dx + root.tabs.length) % root.tabs.length
      setTab(root.tabs[next])
      return
    }
    if (root.rowCount === 0) return
    if (!root.cursorActive) {
      root.cursorActive = true
    } else {
      root.rowIndex = Math.max(0, Math.min(root.rowCount - 1, root.rowIndex + dy))
    }
    root.confirmRemoveId = ""
    Qt.callLater(root.scrollCursorIntoView)
  }

  function scrollCursorIntoView() {
    var item = root.tab === "projects" ? projectRepeater.itemAt(root.rowIndex)
      : root.rowIndex < root.installedCount ? ideRepeater.itemAt(root.rowIndex)
      : availableRepeater.itemAt(root.rowIndex - root.installedCount)
    if (!item) return
    var top = item.mapToItem(column, 0, 0).y
    var bottom = top + item.height
    if (top < flick.contentY) flick.contentY = Math.max(0, top - Style.space(4))
    else if (bottom > flick.contentY + flick.height) flick.contentY = bottom - flick.height + Style.space(4)
  }

  // ---- Text ------------------------------------------------------------------

  function formatSize(bytes) {
    var gb = bytes / 1e9
    if (gb >= 1) return strings.t("size.gb").arg(Commons.I18n.formatNumber(gb, 1))
    return strings.t("size.mb").arg(Commons.I18n.formatNumber(Math.round(bytes / 1e6), 0))
  }

  function percent(fraction) {
    return Commons.I18n.formatNumber(Math.round(fraction * 100), 0)
  }

  function ideStatus(ide) {
    if (root.jobId === ide.id) {
      if (root.jobKind === "remove") return strings.t("status.removing")
      if (root.jobPhase === "download") {
        return strings.t("status.download").arg(formatSize(root.jobDone)).arg(formatSize(root.jobTotal))
      }
      if (root.jobPhase === "verify") return strings.t("status.verify")
      if (root.jobPhase === "unpack") return strings.t("status.unpack").arg(percent(root.jobFraction))
      return strings.t("status.starting")
    }
    if (root.confirmRemoveId === ide.id) return strings.t("status.confirmRemove")
    if (ide.running) {
      if (ide.update && ide.latest !== "") return strings.t("status.runningUpdate").arg(ide.installed).arg(ide.latest)
      return strings.t("status.running").arg(ide.installed)
    }
    if (ide.installed !== "") {
      if (ide.update && ide.latest !== "") return strings.t("status.update").arg(ide.installed).arg(ide.latest)
      return strings.t("status.installed").arg(ide.installed)
    }
    if (ide.latest === "") return strings.t("status.notInstalled")
    return strings.t("status.available").arg(ide.latest).arg(formatSize(ide.size))
  }

  function shortPath(path) {
    if (root.homeDir !== "" && path.indexOf(root.homeDir + "/") === 0) return "~" + path.slice(root.homeDir.length)
    return path
  }

  function ago(ms) {
    if (ms <= 0) return ""
    var minutes = Math.floor((root.nowMs - ms) / 60000)
    if (minutes < 1) return strings.t("ago.now")
    if (minutes < 60) return strings.tn("ago.minutes", minutes).arg(Commons.I18n.formatNumber(minutes, 0))
    var hours = Math.floor(minutes / 60)
    if (hours < 24) return strings.tn("ago.hours", hours).arg(Commons.I18n.formatNumber(hours, 0))
    var days = Math.floor(hours / 24)
    return strings.tn("ago.days", days).arg(Commons.I18n.formatNumber(days, 0))
  }

  readonly property string summary: {
    if (root.jobError !== "") return root.jobError
    if (root.listError !== "") return root.listError
    if (!root.loaded) return strings.t("summary.loading")
    if (root.updateCount > 0) {
      return strings.tn("summary.updates", root.updateCount).arg(Commons.I18n.formatNumber(root.updateCount, 0))
    }
    return strings.tn("summary.installed", root.installedCount).arg(Commons.I18n.formatNumber(root.installedCount, 0))
  }

  // ---- Lifecycle -------------------------------------------------------------

  // omarchy-shell jbtools toggle | page projects — handy for keybindings.
  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refresh(false); return "ok" }
    function page(name: string): string {
      if (root.tabs.indexOf(name) < 0) return "unknown page: " + name
      root.open()
      Qt.callLater(function() { root.setTab(name) })
      return "ok"
    }
  }

  Component.onCompleted: {
    refresh(true)
    // Also brings each IDE's options file up to date after a login.
    vmProc.running = true
  }

  onOpenedChanged: {
    if (!opened) {
      confirmRemoveId = ""
      confirmClean = false
      return
    }
    settingsError = ""
    if (tab === "settings") refreshSettings()
    cursorActive = false
    rowIndex = 0
    flick.contentY = 0
    nowMs = Date.now()
    refresh(false)
  }

  Process {
    id: listProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyList(text)
    }
  }

  Process {
    id: projectsProc
    command: [root.helper, "projects"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyProjects(text)
    }
  }

  Process {
    id: vmProc
    command: [root.helper, "vmoptions", "show"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyVmOptions(text)
    }
  }

  Process {
    id: cleanReportProc
    command: [root.helper, "clean", "--dry-run"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyCleanReport(text)
    }
  }

  Process {
    id: settingsProc
    stdout: SplitParser {
      onRead: function(line) {
        var event = null
        try { event = JSON.parse(line) } catch (e) {}
        if (event && event.event === "error") root.settingsError = root.clean(event.message, 200)
      }
    }
    onExited: function(exitCode) {
      if (exitCode !== 0 && root.settingsError === "") root.settingsError = strings.t("error.job")
      root.refreshSettings()
    }
  }

  // Keeps "running" honest while the panel is open.
  Timer {
    interval: 3000
    repeat: true
    running: root.opened && root.tab === "tools"
    onTriggered: root.refreshRunning()
  }

  Process {
    id: jobProc
    stdout: SplitParser { onRead: function(line) { root.handleJobLine(line) } }
    onExited: function(exitCode) {
      if (root.jobCancelled) root.jobError = ""
      else if (exitCode !== 0 && root.jobError === "") root.jobError = strings.t("error.job")
      root.jobId = ""
      root.jobKind = ""
      root.jobPhase = ""
      root.jobDone = 0
      root.jobTotal = 0
      root.jobCancelled = false
      root.refresh(true)
    }
  }

  // ---- Bar -------------------------------------------------------------------

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F09AC}"
    // A running install shows how far along it is, right in the bar.
    labelText: root.jobKind === "install" && root.jobTotal > 0 && !(root.bar && root.bar.vertical)
      ? root.percent(root.jobFraction) + "%" : ""
    tooltipText: root.opened ? ""
      : root.updateCount > 0
        ? strings.tn("summary.updates", root.updateCount).arg(Commons.I18n.formatNumber(root.updateCount, 0))
        : strings.t("tooltip")
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.refresh(false)
      else root.toggle()
    }
  }

  // ---- Panel -----------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(620))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: if (root.cursorActive) root.activate(root.rowIndex)
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onDeleteRequested: root.removeAtCursor()
      onTextKey: function(t) {
        var key = t.toLowerCase()
        if (key === "r") root.refresh(false)
        else if (key === "1") root.setTab("tools")
        else if (key === "2") root.setTab("projects")
        else if (key === "3") root.setTab("settings")
        else if (key === "u") root.updateAtCursor()
        else if (key === "c") root.cancelJob()
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        Controls.ScrollBar.vertical: Controls.ScrollBar { policy: Controls.ScrollBar.AsNeeded }

        Column {
          id: column
          x: Style.space(2)
          width: flick.width - Style.space(4)
          spacing: Style.space(12)

          // Title, one status line, and refresh.
          Item {
            width: parent.width
            implicitHeight: Math.max(heading.implicitHeight, refreshButton.implicitHeight)

            Column {
              id: heading
              anchors.left: parent.left
              anchors.right: refreshButton.left
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Text {
                textFormat: Text.PlainText
                text: strings.t("title")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtitle
                font.bold: true
              }

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: root.summary
                color: root.jobError !== "" || root.listError !== "" ? root.urgent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
                maximumLineCount: 3
                elide: Text.ElideRight
              }
            }

            PanelActionButton {
              id: refreshButton
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              iconText: "\u{F0450}"
              tooltipText: strings.t("action.refresh")
              foreground: root.foreground
              fontFamily: root.fontFamily
              enabled: !listProc.running
              onClicked: root.refresh(false)
            }
          }

          ButtonGroup {
            options: [
              { value: "tools", label: strings.t("tab.tools") },
              { value: "projects", label: strings.t("tab.projects") },
              { value: "settings", label: strings.t("tab.settings") }
            ]
            value: root.tab
            focusable: false
            foreground: root.foreground
            fontFamily: root.fontFamily
            onChanged: function(value) { root.setTab(value) }
          }

          // ---- Tools ---------------------------------------------------------

          Column {
            visible: root.tab === "tools"
            width: parent.width
            spacing: Style.space(2)

            // root.ides lists the installed IDEs first, so the two halves keep
            // its row numbers: the second starts where the first ends.
            Repeater {
              id: ideRepeater
              model: root.ides.slice(0, root.installedCount)
              IdeRow {}
            }

            // A line between what is installed and what could be.
            Item {
              visible: root.installedCount > 0 && root.installedCount < root.ides.length
              width: parent.width
              implicitHeight: Style.space(13)

              PanelSeparator {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                foreground: root.foreground
              }
            }

            Repeater {
              id: availableRepeater
              model: root.ides.slice(root.installedCount)
              IdeRow { offset: root.installedCount }
            }
          }

          // ---- Projects ------------------------------------------------------

          Column {
            visible: root.tab === "projects"
            width: parent.width
            spacing: Style.space(2)

            Repeater {
              id: projectRepeater
              model: root.projects
              ProjectRow {}
            }

            Text {
              textFormat: Text.PlainText
              visible: root.projects.length === 0
              width: parent.width
              text: strings.t("projects.empty")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              wrapMode: Text.Wrap
              topPadding: Style.space(8)
              bottomPadding: Style.space(8)
            }
          }

          // ---- Settings ------------------------------------------------------

          Column {
            visible: root.tab === "settings"
            width: parent.width
            spacing: Style.space(14)

            Text {
              textFormat: Text.PlainText
              visible: root.settingsError !== ""
              width: parent.width
              text: root.settingsError
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }

            Column {
              width: parent.width
              spacing: Style.space(10)

              SectionTitle { text: strings.t("heap.title") }

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: strings.t("heap.hint")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.Wrap
              }

              Repeater {
                model: root.vmScopes
                ScopeRow {}
              }
            }

            PanelSeparator { foreground: root.foreground }

            Column {
              width: parent.width
              spacing: Style.space(6)

              SectionTitle { text: strings.t("clean.title") }

              CursorSurface {
                id: cleanRow
                width: parent.width
                readonly property bool canClean: root.cleanReclaimable > 0 && !settingsProc.running
                hasCursor: canClean && root.settingsHover === "clean"
                foreground: root.foreground
                implicitHeight: cleanLabels.implicitHeight + Style.spacing.rowPaddingX

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: cleanRow.canClean ? Qt.PointingHandCursor : Qt.ArrowCursor
                  onEntered: root.settingsHover = "clean"
                  onExited: { root.settingsHover = ""; root.confirmClean = false }
                  onClicked: root.cleanUp()
                }

                ColumnLayout {
                  id: cleanLabels
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(10)
                  spacing: Style.space(1)

                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: !root.cleanLoaded ? strings.t("summary.loading")
                      : root.confirmClean ? strings.t("clean.confirm").arg(root.formatSize(root.cleanReclaimable))
                      : root.cleanReclaimable > 0 ? strings.t("clean.free").arg(root.formatSize(root.cleanReclaimable))
                      : strings.t("clean.nothing")
                    color: root.confirmClean ? root.urgent : root.foreground
                    opacity: root.cleanReclaimable > 0 ? 1.0 : 0.7
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: root.cleanReclaimable > 0
                    elide: Text.ElideRight
                  }

                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: root.cleanKept > 0
                      ? strings.t("clean.kept").arg(root.formatSize(root.cleanKept))
                      : strings.t("clean.hint")
                    color: root.dim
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
  }

  function removeAtCursor() {
    if (root.tab !== "tools" || !root.cursorActive) return
    var ide = root.ides[root.rowIndex]
    if (ide && ide.installed !== "" && !ide.running) root.remove(ide.id)
  }

  function updateAtCursor() {
    if (root.tab !== "tools" || !root.cursorActive) return
    var ide = root.ides[root.rowIndex]
    if (ide && ide.update && !ide.running) root.install(ide.id)
  }

  // ---- Rows ------------------------------------------------------------------

  component IdeRow: CursorSurface {
    id: ideRow
    required property var modelData
    required property int index
    // Where this row's list starts within root.ides.
    property int offset: 0
    readonly property int row: index + offset
    readonly property var ide: modelData
    readonly property bool busy: root.jobId === ide.id
    readonly property bool isInstalled: ide.installed !== ""
    readonly property bool armed: root.confirmRemoveId === ide.id

    width: parent ? parent.width : implicitWidth
    hasCursor: root.cursorActive && root.tab === "tools" && root.rowIndex === row
    foreground: root.foreground
    implicitHeight: ideLabels.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: { root.cursorActive = true; root.rowIndex = ideRow.row }
      onClicked: root.activate(ideRow.row)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(4)

      ColumnLayout {
        id: ideLabels
        Layout.fillWidth: true
        spacing: Style.space(1)

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)

          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: !runningDot.visible
            text: ideRow.ide.name
            color: root.foreground
            opacity: ideRow.isInstalled || ideRow.busy ? 1.0 : 0.7
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: ideRow.isInstalled
            elide: Text.ElideRight
          }

          // Running.
          Rectangle {
            id: runningDot
            visible: ideRow.ide.running
            Layout.alignment: Qt.AlignVCenter
            implicitWidth: Style.space(7)
            implicitHeight: Style.space(7)
            radius: width / 2
            color: Commons.Color.accent
          }

          Item { visible: runningDot.visible; Layout.fillWidth: true }
        }

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: root.ideStatus(ideRow.ide)
          color: ideRow.armed ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      PanelActionButton {
        visible: ideRow.busy && root.jobKind === "install"
        iconText: "\u{F0156}"
        tooltipText: strings.t("action.cancel")
        foreground: root.foreground
        hoverColor: root.urgent
        fontFamily: root.fontFamily
        onClicked: root.cancelJob()
      }

      PanelActionButton {
        visible: !ideRow.busy && ideRow.isInstalled && ideRow.ide.update
        enabled: root.jobId === "" && !ideRow.ide.running
        opacity: enabled ? 1.0 : 0.4
        iconText: "\u{F06B0}"
        tooltipText: ideRow.ide.running ? strings.t("action.closeFirst") : strings.t("action.update").arg(ideRow.ide.latest)
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: root.install(ideRow.ide.id)
      }

      PanelActionButton {
        visible: !ideRow.busy && ideRow.isInstalled
        enabled: root.jobId === "" && !ideRow.ide.running
        opacity: enabled ? 1.0 : 0.4
        iconText: "\u{F0A79}"
        tooltipText: ideRow.ide.running ? strings.t("action.closeFirst")
          : ideRow.armed ? strings.t("action.confirmRemove") : strings.t("action.remove")
        foreground: ideRow.armed ? root.urgent : root.foreground
        hoverColor: root.urgent
        fontFamily: root.fontFamily
        onClicked: root.remove(ideRow.ide.id)
      }

      PanelActionButton {
        visible: !ideRow.busy && !ideRow.isInstalled
        enabled: root.jobId === "" && ideRow.ide.latest !== ""
        iconText: "\u{F01DA}"
        tooltipText: strings.t("action.install")
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: root.install(ideRow.ide.id)
      }
    }

    // Download and unpack progress along the row's bottom edge.
    Rectangle {
      visible: ideRow.busy && root.jobTotal > 0
      anchors.left: parent.left
      anchors.bottom: parent.bottom
      anchors.leftMargin: Style.space(10)
      height: Math.max(2, Style.space(2))
      width: (parent.width - Style.space(20)) * root.jobFraction
      radius: height / 2
      color: root.foreground
      opacity: 0.7
    }
  }

  component SectionTitle: Text {
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    font.letterSpacing: 1.2
    font.capitalization: Font.AllUppercase
  }

  // One scope's maximum heap, and the way into the rest of its options.
  component ScopeRow: Column {
    id: scopeRow
    required property var modelData
    readonly property var scope: modelData
    readonly property bool isDefault: scope.id === "default"
    readonly property string caption: root.scopeCaption(scope)

    width: parent ? parent.width : implicitWidth
    spacing: Style.space(4)

    Item {
      width: parent.width
      implicitHeight: Math.max(scopeLabels.implicitHeight, editButton.implicitHeight)

      Column {
        id: scopeLabels
        anchors.left: parent.left
        anchors.right: editButton.left
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: scopeRow.isDefault ? strings.t("heap.allIdes") : scopeRow.scope.name
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
          elide: Text.ElideRight
        }

        Text {
          textFormat: Text.PlainText
          visible: scopeRow.caption !== ""
          width: parent.width
          text: scopeRow.caption
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      PanelActionButton {
        id: editButton
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        iconText: "\u{F03EB}"
        tooltipText: strings.t("options.edit")
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: root.editOptions(scopeRow.scope.id)
      }
    }

    ButtonGroup {
      options: root.heapOptions(scopeRow.isDefault)
      value: root.heapChoice(scopeRow.scope.heap)
      focusable: false
      enabled: !settingsProc.running
      foreground: root.foreground
      fontFamily: root.fontFamily
      fontSize: Style.font.caption
      onChanged: function(value) { root.setHeap(scopeRow.scope.id, value) }
    }
  }

  component ProjectRow: CursorSurface {
    id: projectRow
    required property var modelData
    required property int index
    readonly property var project: modelData

    width: parent ? parent.width : implicitWidth
    hasCursor: root.cursorActive && root.tab === "projects" && root.rowIndex === index
    foreground: root.foreground
    implicitHeight: projectLabels.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: { root.cursorActive = true; root.rowIndex = projectRow.index }
      onClicked: root.activate(projectRow.index)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(8)

      ColumnLayout {
        id: projectLabels
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: projectRow.project.name
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
          elide: Text.ElideRight
        }

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: root.shortPath(projectRow.project.path)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideMiddle
        }
      }

      ColumnLayout {
        spacing: Style.space(1)

        Text {
          textFormat: Text.PlainText
          Layout.alignment: Qt.AlignRight
          text: projectRow.project.ideName
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }

        Text {
          textFormat: Text.PlainText
          Layout.alignment: Qt.AlignRight
          text: root.ago(projectRow.project.opened)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
