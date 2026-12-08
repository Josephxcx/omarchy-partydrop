import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Store.js" as Store

Panel {
  id: root
  moduleName: "joseph.copyparty"
  ipcTarget: "joseph.copyparty"
  manageIpc: false

  // Preview overrides for `omarchy agent look plugin --set ...`
  property string previewStatus: ""
  property int previewPercent: 0

  // Synced snapshot state from Store.js (shared across all monitors).
  property string target: "movies"
  property string folderMode: "root"
  property string subfolder: ""
  property var movieFolders: []
  property var showFolders: []
  property int threads: 4
  property bool deleteAfter: false
  property bool picking: false
  property int runningJobId: 0
  property bool paused: false
  property var queue: []

  // Keyboard cursor tracking inside the panel.
  property bool cursorActive: false
  property int queueCursorIndex: 0
  property int _activeUploadProcessJobId: 0
  property var _pendingUploadJob: null
  property string _pickOutput: ""
  property string _pickMode: "folders"
  property string _folderListOutput: ""
  property string fixedEdge: "center"
  property Item activeAnchor: button
  readonly property var hostParent: root.parent ? root.parent.parent : null

  readonly property Item panelFlick: panel.loadedContent ? panel.loadedContent.panelFlick : null
  readonly property Item queueColumn: panel.loadedContent ? panel.loadedContent.queueColumn : null
  readonly property Item folderDropdownItem: panel.loadedContent ? panel.loadedContent.folderDropdown : null
  readonly property Item newFolderFieldItem: panel.loadedContent ? panel.loadedContent.newFolderField : null

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.45)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string serverUrl: String(setting("serverUrl", "https://files.josephxcx.duckdns.org")).replace(/\/+$/, "")
  readonly property string moviesPath: String(setting("moviesPath", "movies")).replace(/^\/+|\/+$/g, "")
  readonly property string showsPath: String(setting("showsPath", "shows")).replace(/^\/+|\/+$/g, "")
  readonly property int defaultThreads: Math.max(1, Math.min(12, Number(setting("defaultThreads", 4)) || 4))
  readonly property int hashCores: Math.max(1, Math.min(16, Number(setting("hashCores", 3)) || 3))
  readonly property string rcloneRemote: String(setting("rcloneRemote", "OCIMedia-dav")).trim()
  readonly property bool notifyOnFinish: setting("notifyOnFinish", true) !== false
  readonly property string mountRoot: String(setting("mountRoot", "~/Media/copyparty")).trim() || "~/Media/copyparty"
  readonly property bool defaultDeleteAfterUpload: setting("defaultDeleteAfterUpload", false) === true
  readonly property bool rememberDeleteToggle: setting("rememberDeleteToggle", false) === true
  readonly property string deleteMode: String(setting("deleteMode", "Trash")).trim().toLowerCase() === "permanent" ? "permanent" : "trash"
  readonly property bool isPermanentDeleteMode: deleteMode === "permanent"

  onDefaultDeleteAfterUploadChanged: Store.syncDeleteSettings(defaultDeleteAfterUpload, rememberDeleteToggle)
  onRememberDeleteToggleChanged: Store.syncDeleteSettings(defaultDeleteAfterUpload, rememberDeleteToggle)

  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/+$/, "")
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy"
  readonly property string statePath: stateDir + "/joseph.copyparty.json"

  readonly property var threadStops: [2, 4, 6, 8]
  readonly property var activeJob: findFeaturedJob(queue)
  readonly property bool hasActiveOrPaused: activeJob !== null
    && (activeJob.status === "scanning" || activeJob.status === "hashing"
        || activeJob.status === "uploading" || activeJob.status === "finalizing"
        || activeJob.status === "verifying" || activeJob.status === "cleaning"
        || activeJob.status === "paused")
  readonly property bool hasFinishedJobs: hasFinishedIn(queue)

  readonly property string barStateMode: {
    if (previewStatus !== "") return previewStatus
    if (activeJob) {
      if (activeJob.status === "scanning" || activeJob.status === "hashing") return "hashing"
      if (activeJob.status === "uploading" || activeJob.status === "finalizing"
          || activeJob.status === "verifying" || activeJob.status === "cleaning") return activeJob.status
      if (activeJob.status === "paused") return "paused"
      if (activeJob.status === "error") return "error"
    }
    return "idle"
  }

  readonly property int barPercent: {
    if (previewStatus !== "") return Math.max(0, Math.min(100, previewPercent))
    if (!activeJob) return 0
    if (activeJob.status === "hashing") return Math.round(activeJob.hashPct || 0)
    return Math.round(activeJob.pct || 0)
  }

  readonly property color barCloudColor: {
    if (barStateMode === "error") return urgent
    if (barStateMode === "hashing" || barStateMode === "uploading"
        || barStateMode === "finalizing" || barStateMode === "verifying"
        || barStateMode === "cleaning") return accent
    if (barStateMode === "paused") return Qt.darker(barForeground, 1.45)
    return barForeground
  }

  readonly property string barTooltip: {
    var mode = barStateMode
    if (mode === "idle") return strings.t("tooltip.idle")
    if (previewStatus !== "") {
      return strings.t("tooltip.uploading").arg("Movies").arg("Preview").arg(String(barPercent)).arg("12.4 MB/s")
    }
    if (!activeJob) return strings.t("tooltip.idle")
    var dest = targetDisplayName(activeJob.target)
    var name = Store.sanitizeText(activeJob.label)
    if (mode === "error") return strings.t("tooltip.error").arg(activeJob.error || strings.t("status.error"))
    if (mode === "paused") return strings.t("tooltip.paused").arg(dest).arg(name).arg(String(barPercent))
    if (mode === "hashing") return strings.t("tooltip.hashing").arg(dest).arg(name).arg(String(barPercent))
    if (mode === "verifying") return strings.t("tooltip.verifying").arg(dest).arg(name)
    if (mode === "cleaning") return strings.t("tooltip.cleaning").arg(dest).arg(name)
    var spd = Store.formatSpeed(activeJob.speedBps) || "…"
    return strings.t("tooltip.uploading").arg(dest).arg(name).arg(String(barPercent)).arg(spd)
  }

  readonly property string heroMetaText: {
    var mode = barStateMode
    if (mode === "hashing") return strings.t("meta.hashing").arg(String(barPercent))
    if (mode === "uploading") {
      var spd = activeJob ? Store.formatSpeed(activeJob.speedBps) : ""
      return spd !== ""
        ? strings.t("meta.uploading").arg(String(barPercent)).arg(spd)
        : strings.t("meta.uploadingNoSpeed").arg(String(barPercent))
    }
    if (mode === "finalizing") return strings.t("meta.finalizing").arg(String(barPercent))
    if (mode === "verifying") return strings.t("meta.verifying").arg(String(barPercent))
    if (mode === "cleaning") return strings.t("meta.cleaning")
    if (mode === "paused") return strings.t("meta.paused").arg(String(barPercent))
    if (mode === "error") return strings.t("meta.error")
    var destText = targetDisplayName(target) + (subfolder !== "" ? "/" + Store.sanitizeText(subfolder) : "")
    if (deleteAfter) {
      return strings.t(isPermanentDeleteMode ? "meta.readyDelete" : "meta.readyTrash").arg(destText)
    }
    return strings.t("meta.ready").arg(destText)
  }

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function findFeaturedJob(list) {
    if (!list || list.length === 0) return null
    for (var i = 0; i < list.length; i++) {
      var s = list[i].status
      if (s === "uploading" || s === "hashing" || s === "scanning"
          || s === "finalizing" || s === "verifying" || s === "cleaning") return list[i]
    }
    for (var j = 0; j < list.length; j++) {
      if (list[j].status === "paused") return list[j]
    }
    for (var k = 0; k < list.length; k++) {
      if (list[k].status === "queued") return list[k]
    }
    for (var m = list.length - 1; m >= 0; m--) {
      if (list[m].status === "error") return list[m]
    }
    return null
  }

  function hasFinishedIn(list) {
    if (!list) return false
    for (var i = 0; i < list.length; i++) {
      if (list[i].status === "done" || list[i].status === "error") return true
    }
    return false
  }

  function threadStopIndex(val) {
    var v = Number(val) || 4
    var bestIdx = 1
    var bestDiff = 999
    for (var i = 0; i < threadStops.length; i++) {
      var diff = Math.abs(threadStops[i] - v)
      if (diff < bestDiff) {
        bestDiff = diff
        bestIdx = i
      }
    }
    return bestIdx
  }

  function targetDisplayName(t) {
    return t === "shows" ? strings.t("target.shows") : strings.t("target.movies")
  }

  function jobDestinationLabel(job) {
    if (!job) return ""
    var base = job.target === "shows" ? showsPath : moviesPath
    return job.subfolder ? (base + "/" + job.subfolder) : base
  }

  function destinationUrlFor(job) {
    var base = serverUrl + "/" + encodePathSegments(job.target === "shows" ? showsPath : moviesPath)
    if (job.subfolder) base += "/" + encodePathSegments(job.subfolder)
    return base + "/"
  }

  function encodePathSegments(rel) {
    var parts = String(rel || "").split("/")
    var encoded = []
    for (var i = 0; i < parts.length; i++) {
      if (parts[i]) encoded.push(encodeURIComponent(parts[i]))
    }
    return encoded.join("/")
  }

  function syncFromStore(snap) {
    target = snap.target
    folderMode = snap.folderMode
    subfolder = snap.subfolder
    movieFolders = snap.movieFolders
    showFolders = snap.showFolders
    threads = snap.threads
    deleteAfter = Boolean(snap.deleteAfter)
    picking = snap.picking
    runningJobId = snap.runningJobId
    paused = snap.paused
    queue = snap.queue
    if (queueCursorIndex >= queue.length) queueCursorIndex = Math.max(0, queue.length - 1)
    syncFolderDropdownValue()
  }

  function folderOptionsForTarget() {
    var baseLabel = "/" + (target === "shows" ? showsPath : moviesPath) + "/"
    var opts = [
      { value: "__root__", label: strings.t("folder.topLevel").arg(baseLabel) },
      { value: "__new__", label: strings.t("folder.newOption") }
    ]
    var list = target === "shows" ? showFolders : movieFolders
    var hasCurrent = false
    for (var i = 0; i < list.length; i++) {
      var name = String(list[i] || "")
      if (!name) continue
      if (folderMode === "existing" && name === subfolder) hasCurrent = true
      opts.push({ value: name, label: name })
    }
    if (folderMode === "existing" && subfolder !== "" && !hasCurrent) {
      opts.push({ value: subfolder, label: subfolder })
    }
    return opts
  }

  function desiredDropdownValue() {
    if (folderMode === "new") return "__new__"
    if (folderMode === "existing" && subfolder !== "") return subfolder
    return "__root__"
  }

  function syncFolderDropdownValue() {
    if (!folderDropdownItem) return
    var wanted = desiredDropdownValue()
    if (folderDropdownItem.value !== wanted) folderDropdownItem.value = wanted
  }

  function refreshFolders() {
    if (folderProcess.running) return
    _folderListOutput = ""
    folderProcess.command = [
      "python3",
      pluginDir + "/list_folders.py",
      "--mount-root", mountRoot,
      "--server-url", serverUrl,
      "--movies-path", moviesPath,
      "--shows-path", showsPath,
      "--rclone-remote", rcloneRemote
    ]
    folderProcess.running = true
  }

  function savePersistedState(obj) {
    stateFile.setText(JSON.stringify(obj, null, 2) + "\n")
  }

  function openPicker(mode) {
    if (picking || pickProcess.running) return
    _pickMode = mode === "files" ? "files" : "folders"
    _pickOutput = ""
    Store.setPicking(true)
    // Close the overlay panel so the portal picker (folio-chooser) opens
    // cleanly in front rather than behind WlrLayer.Overlay.
    root.close()
    var args = [
      "python3",
      pluginDir + "/pick_items.py",
      "--mode", _pickMode,
      "--initial-dir", Quickshell.env("HOME") + "/Downloads"
    ]
    pickProcess.command = args
    pickProcess.running = true
  }

  function startUploadJob(job) {
    if (!job) return
    if (uploadProcess.running) {
      _pendingUploadJob = job
      return
    }
    _pendingUploadJob = null
    _activeUploadProcessJobId = job.id
    var url = destinationUrlFor(job)
    var cmd = [
      "python3",
      pluginDir + "/uploader.py",
      "--url", url,
      "--threads", String(threads),
      "--cores", String(hashCores),
      "--rclone-remote", rcloneRemote,
      "--mount-root", mountRoot
    ]
    if (job.deleteAfter) {
      cmd.push("--delete-after", "--delete-mode", deleteMode)
    }
    cmd.push("--")
    for (var i = 0; i < job.paths.length; i++) cmd.push(job.paths[i])
    uploadProcess.command = cmd
    uploadProcess.running = true
  }

  function stopUploadJob(jobId) {
    if (_pendingUploadJob && _pendingUploadJob.id === jobId) _pendingUploadJob = null
    if (_activeUploadProcessJobId !== jobId) return
    _activeUploadProcessJobId = 0
    if (uploadProcess.running) uploadProcess.signal(15)
  }

  function notifyJobDone(job) {
    refreshFolders()
    var cs = job ? String(job.cleanupStatus || "none") : "none"
    if (cs === "skipped" || cs === "error") {
      var warnHead = Store.sanitizeText(strings.t("notify.keptTitle"))
      var warnBody = Store.sanitizeText(
        strings.t("notify.keptBody")
          .arg(job.label)
          .arg(jobDestinationLabel(job))
          .arg(job.cleanupError || "Verification failed")
      )
      Quickshell.execDetached([
        "omarchy-notification-send",
        "--app-name", "Copyparty",
        "-g", "󰀦",
        "-u", "critical",
        warnHead,
        warnBody
      ])
      return
    }
    if (!notifyOnFinish) return
    var headline = Store.sanitizeText(strings.t("notify.doneTitle"))
    var bodyKey = "notify.doneBody"
    if (cs === "trashed") bodyKey = "notify.doneTrashedBody"
    else if (cs === "deleted") bodyKey = "notify.doneDeletedBody"
    var body = Store.sanitizeText(strings.t(bodyKey).arg(job.label).arg(jobDestinationLabel(job)))
    Quickshell.execDetached([
      "omarchy-notification-send",
      "--app-name", "Copyparty",
      "-g", "󰅧",
      headline,
      body
    ])
  }

  function notifyJobError(job) {
    var headline = Store.sanitizeText(strings.t("notify.errTitle"))
    var body = Store.sanitizeText(strings.t("notify.errBody").arg(job.label).arg(job.error || "Failed"))
    Quickshell.execDetached([
      "omarchy-notification-send",
      "--app-name", "Copyparty",
      "-g", "󰀦",
      "-u", "critical",
      headline,
      body
    ])
  }

  function jobStatusText(job) {
    if (!job) return ""
    var s = job.status
    if (s === "queued") return strings.t("status.queued")
    if (s === "scanning") return strings.t("status.scanning")
    if (s === "hashing") return strings.t("status.hashing").arg(String(Math.round(job.hashPct || 0)))
    if (s === "uploading") return strings.t("status.uploading").arg(String(Math.round(job.pct || 0)))
    if (s === "finalizing") return strings.t("status.finalizing")
    if (s === "verifying") return strings.t("status.verifying")
    if (s === "cleaning") return strings.t(isPermanentDeleteMode ? "status.cleaningDelete" : "status.cleaningTrash")
    if (s === "paused") return strings.t("status.paused").arg(String(Math.round(job.pct || 0)))
    if (s === "done") {
      if (job.cleanupStatus === "trashed") return strings.t("status.doneTrashed")
      if (job.cleanupStatus === "deleted") return strings.t("status.doneDeleted")
      if (job.cleanupStatus === "skipped" || job.cleanupStatus === "error") {
        return strings.t("status.doneKept").arg(job.cleanupError || "kept")
      }
      return strings.t("status.done")
    }
    if (s === "error") return job.error ? job.error : strings.t("status.error")
    return ""
  }

  function jobRowIcon(job) {
    if (!job) return "󰉋"
    if (job.status === "done") return "󰄬"
    if (job.status === "error") return "󰀦"
    if (job.status === "paused") return "󰏤"
    return job.isFolderBatch ? "󰉋" : "󰈫"
  }

  function moveQueueCursor(dy) {
    if (queue.length === 0) return
    cursorActive = true
    queueCursorIndex = Math.max(0, Math.min(queue.length - 1, queueCursorIndex + dy))
  }

  function reanchor() {
    activeAnchor = null
    activeAnchor = button
  }

  function open() {
    reanchor()
    controller.show()
  }

  Component.onCompleted: Store.register(root)
  Component.onDestruction: Store.unregister(root)

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onFixedEdgeChanged: Qt.callLater(root.reanchor)
  onOpenedChanged: if (opened) {
    reanchor()
    refreshFolders()
    cursorActive = false
    syncFolderDropdownValue()
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() {
      root.syncFolderDropdownValue()
      if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
    })
  }

  Connections {
    target: root.hostParent
    function onParentChanged() { Qt.callLater(root.reanchor) }
  }

  FileView {
    id: stateFile
    path: root.statePath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: {
      if (!Store.leader || Store.leader === root) {
        var parsed = null
        try { parsed = JSON.parse(text()) } catch (e) { parsed = null }
        Store.loadPersistedState(parsed, root.defaultThreads, root.defaultDeleteAfterUpload, root.rememberDeleteToggle)
      }
    }
    onLoadFailed: {
      if (!Store.leader || Store.leader === root) {
        Store.loadPersistedState(null, root.defaultThreads, root.defaultDeleteAfterUpload, root.rememberDeleteToggle)
      }
    }
  }

  Process {
    id: folderProcess
    running: false
    command: []
    stdout: StdioCollector {
      id: folderStdout
      waitForEnd: true
      onStreamFinished: root._folderListOutput = text
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      var raw = String(folderStdout.text || root._folderListOutput || "").trim()
      if (!raw) return
      var parsed = null
      try { parsed = JSON.parse(raw) } catch (e) { parsed = null }
      if (parsed && parsed.ok) {
        Store.setFolders(parsed.movies, parsed.shows)
      }
    }
  }

  Process {
    id: pickProcess
    running: false
    command: []
    stdout: StdioCollector {
      id: pickStdout
      waitForEnd: true
      onStreamFinished: root._pickOutput = text
    }
    onExited: function(exitCode) {
      Store.setPicking(false)
      var raw = String(pickStdout.text || root._pickOutput || "").trim()
      if (!raw) return
      var parsed = null
      try { parsed = JSON.parse(raw) } catch (e) { parsed = null }
      if (!parsed) return
      if (parsed.ok && !parsed.cancelled && Array.isArray(parsed.paths) && parsed.paths.length > 0) {
        Store.enqueueBatch(parsed.paths, root._pickMode === "folders")
        root.open()
      } else if (!parsed.ok) {
        var msg = Store.sanitizeText(parsed.error || ("Picker failed (exit " + String(exitCode) + ")"))
        Quickshell.execDetached([
          "omarchy-notification-send",
          "--app-name", "Copyparty",
          "-g", "󰀦",
          "-u", "critical",
          "Copyparty picker error",
          msg
        ])
      }
    }
  }

  Process {
    id: uploadProcess
    running: false
    command: []
    stdout: SplitParser {
      onRead: function(line) {
        var jobId = root._activeUploadProcessJobId
        if (jobId === 0) return
        var trimmed = String(line || "").trim()
        if (!trimmed) return
        var ev = null
        try { ev = JSON.parse(trimmed) } catch (e) { ev = null }
        if (ev) Store.handleJobEvent(jobId, ev)
      }
    }
    onExited: function(exitCode) {
      var jobId = root._activeUploadProcessJobId
      root._activeUploadProcessJobId = 0
      if (jobId !== 0) Store.handleJobExited(jobId, exitCode)
      if (root._pendingUploadJob) {
        var nextJob = root._pendingUploadJob
        root._pendingUploadJob = null
        root.startUploadJob(nextJob)
      }
    }
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function pauseResume(): string { Store.togglePauseResume(); return "ok" }
    function status(): string { return root.barStateMode + " " + String(root.barPercent) + "%" }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    tooltipText: root.barTooltip
    fixedWidth: button.vertical ? -1 : Math.max(Style.bar.iconSlot, cloudBarIcon.width + Style.space(10))
    fixedHeight: button.vertical ? Math.max(Style.bar.iconSlot, cloudBarIcon.height + Style.space(10)) : -1

    CloudUploadIcon {
      id: cloudBarIcon
      anchors.centerIn: parent
      scale: button.pressScale
      iconSize: Math.max(Style.bar.iconSize, Math.round(button.barSize * 0.65))
      color: root.barCloudColor
      innerColor: root.bar && !root.bar.transparent ? root.bar.background : Commons.Color.background
      stateMode: root.barStateMode
      percent: root.barPercent
      fontFamily: root.fontFamily
    }

    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) {
        if (root.hasActiveOrPaused) Store.togglePauseResume()
        else root.toggle()
      } else {
        root.toggle()
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.activeAnchor
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(580))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      property alias queueColumn: queueColumn
      property alias folderDropdown: folderDropdown
      property alias newFolderField: newFolderField

      implicitHeight: column.implicitHeight
      anchors.fill: parent

      onMoveRequested: function(dx, dy) {
        if (folderDropdown.popupOpen) return
        if (dy !== 0) root.moveQueueCursor(dy)
      }
      onCloseRequested: {
        if (folderDropdown.popupOpen) {
          folderDropdown.close()
          return
        }
        root.close()
      }
      onTabRequested: function(direction) {
        if (folderDropdown.popupOpen) folderDropdown.close()
        root.switchPanel(direction)
      }
      onTextKey: function(t) {
        if (folderDropdown.popupOpen) return
        if (t === "p" || t === "P" || t === " ") {
          if (root.hasActiveOrPaused) Store.togglePauseResume()
        } else if (t === "f" || t === "F") {
          root.openPicker("folders")
        } else if (t === "i" || t === "I") {
          root.openPicker("files")
        }
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          Item {
            id: header
            width: parent.width
            implicitHeight: hero.implicitHeight

            // Exposed onto header so trailingControl reaches outer panel state cleanly.
            readonly property color fg: root.foreground
            readonly property string ff: root.fontFamily
            readonly property bool isPicking: root.picking
            readonly property var tr: strings
            function addFolders() { root.openPicker("folders") }
            function addFiles() { root.openPicker("files") }

            PanelHero {
              id: hero
              width: parent.width
              title: strings.t("title")
              meta: root.heroMetaText
              foreground: root.foreground
              fontFamily: root.fontFamily
              iconComponent: Component {
                CloudUploadIcon {
                  iconSize: Style.font.display * 0.85
                  color: root.barStateMode === "idle" ? root.foreground : root.barCloudColor
                  stateMode: root.barStateMode
                  percent: root.barPercent
                  fontFamily: root.fontFamily
                }
              }

              trailingControl: Component {
                Row {
                  spacing: Style.space(6)
                  opacity: header.isPicking ? 0.5 : 1.0

                  Button {
                    iconText: "󰉗"
                    text: header.tr.t("action.addFolders")
                    tooltipText: header.tr.t("action.addFoldersTip")
                    bordered: true
                    foreground: header.fg
                    fontFamily: header.ff
                    fontSize: Style.font.bodySmall
                    iconSize: Style.font.body
                    horizontalPadding: Style.space(8)
                    verticalPadding: Style.space(5)
                    onClicked: header.addFolders()
                  }

                  Button {
                    iconText: "󰝒"
                    text: header.tr.t("action.addFiles")
                    tooltipText: header.tr.t("action.addFilesTip")
                    bordered: true
                    foreground: header.fg
                    fontFamily: header.ff
                    fontSize: Style.font.bodySmall
                    iconSize: Style.font.body
                    horizontalPadding: Style.space(8)
                    verticalPadding: Style.space(5)
                    onClicked: header.addFiles()
                  }
                }
              }
            }
          }

          // Destination toggle (Movies | Shows)
          ButtonGroup {
            id: targetSwitch
            foreground: root.foreground
            accent: root.accent
            fontFamily: root.fontFamily
            fontSize: Style.font.bodySmall
            value: root.target
            options: [
              { value: "movies", label: strings.t("target.movies"), icon: "󰎁" },
              { value: "shows", label: strings.t("target.shows"), icon: "󰔂" }
            ]
            onChanged: function(val) { Store.setTarget(val) }
          }

          readonly property real _rowLabelW: Math.max(connLabel.implicitWidth, folderLabel.implicitWidth, cleanupLabel.implicitWidth)

          // Notched Omarchy slider for parallel connections (2, 4, 6, 8)
          RowLayout {
            width: parent.width
            spacing: Style.space(10)

            Text {
              id: connLabel
              textFormat: Text.PlainText
              text: strings.t("threads.label")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              Layout.preferredWidth: column._rowLabelW
              Layout.alignment: Qt.AlignVCenter
            }

            PanelSlider {
              id: threadsSlider
              Layout.fillWidth: true
              bar: root.bar
              minimum: 0
              maximum: root.threadStops.length - 1
              step: 1
              integer: true
              tickCount: root.threadStops.length
              tickColor: Commons.Color.popups.background
              trackColor: Qt.alpha(root.foreground, 0.16)
              fillColor: root.accent
              knobColor: root.foreground
              value: root.threadStopIndex(root.threads)
              onReleased: function(v) {
                var idx = Math.max(0, Math.min(root.threadStops.length - 1, Math.round(v)))
                Store.setThreads(root.threadStops[idx])
              }
            }

            Text {
              textFormat: Text.PlainText
              readonly property int displayIdx: Math.max(0, Math.min(root.threadStops.length - 1, Math.round(threadsSlider.liveValue)))
              text: strings.t("threads.pill").arg(Commons.I18n.formatNumber(root.threadStops[displayIdx]))
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              font.bold: true
              horizontalAlignment: Text.AlignRight
              Layout.preferredWidth: Style.space(26)
              Layout.alignment: Qt.AlignVCenter
            }
          }

          // Save inside existing folder or create new folder
          RowLayout {
            width: parent.width
            spacing: Style.space(10)

            Text {
              id: folderLabel
              textFormat: Text.PlainText
              text: strings.t("folder.label")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              Layout.preferredWidth: column._rowLabelW
              Layout.alignment: Qt.AlignVCenter
            }

            Dropdown {
              id: folderDropdown
              Layout.fillWidth: true
              showLabel: false
              foreground: root.foreground
              background: Commons.Color.popups.background
              popupBorder: Commons.Color.popups.border
              accent: root.accent
              fontFamily: root.fontFamily
              options: root.folderOptionsForTarget()
              value: root.desiredDropdownValue()
              Component.onCompleted: value = root.desiredDropdownValue()

              Connections {
                target: folderDropdown
                function onChanged(val) {
                  Store.setFolderChoice(val)
                  if (val === "__new__") {
                    Qt.callLater(function() { newFolderField.forceActiveFocus() })
                  } else if (panel.loadedContent) {
                    panel.loadedContent.forceActiveFocus()
                  }
                }
              }
            }
          }

          // Shown only when "+ New folder…" is selected in the dropdown.
          Item {
            visible: root.folderMode === "new"
            width: parent.width
            implicitHeight: newFolderField.implicitHeight

            TextField {
              id: newFolderField
              width: parent.width
              foreground: root.foreground
              accent: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              verticalPadding: Style.space(5)
              trailingPadding: Style.space(28)
              placeholderText: strings.t("folder.newPlaceholder")
              text: root.folderMode === "new" ? root.subfolder : ""
              onTextEdited: Store.setSubfolder(text, false)
              onEditingFinished: {
                Store.setSubfolder(text, true)
                if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
              }
              Keys.onEscapePressed: {
                if (text.trim() === "") Store.setFolderChoice("__root__")
                else Store.setSubfolder(text, true)
                if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
              }
            }

            PanelActionButton {
              id: newFolderClear
              anchors.right: newFolderField.right
              anchors.rightMargin: Style.space(4)
              anchors.verticalCenter: newFolderField.verticalCenter
              iconText: "󰅖"
              tooltipText: strings.t("action.cancel")
              fontSize: Style.font.bodySmall
              size: Style.space(22)
              foreground: root.dim
              hoverColor: root.foreground
              fontFamily: root.fontFamily
              onClicked: {
                newFolderField.text = ""
                Store.setFolderChoice("__root__")
                if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
              }
            }
          }

          // Post-upload local cleanup toggle
          RowLayout {
            width: parent.width
            spacing: Style.space(10)

            Text {
              id: cleanupLabel
              textFormat: Text.PlainText
              text: strings.t("cleanup.label")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              Layout.preferredWidth: column._rowLabelW
              Layout.alignment: Qt.AlignVCenter
            }

            BorderSurface {
              id: cleanupBox
              Layout.fillWidth: true
              implicitHeight: Math.max(Style.spacing.controlHeight, cleanupRow.implicitHeight + Style.space(10))
              radius: Style.cornerRadius
              readonly property color activeTone: root.isPermanentDeleteMode ? root.urgent : root.accent
              color: root.deleteAfter
                ? Style.selectedFillFor(root.foreground, activeTone)
                : Style.controlFill(false, cleanupMouse.containsMouse, root.foreground, activeTone)
              borderSpec: Border.controlSpec(
                cleanupMouse.containsMouse ? "hover-cursor" : "normal",
                root.foreground,
                activeTone
              )

              Behavior on color { ColorAnimation { duration: Style.duration(120) } }

              RowLayout {
                id: cleanupRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(8)
                spacing: Style.space(8)

                Text {
                  textFormat: Text.PlainText
                  text: "󰆴"
                  color: root.deleteAfter ? cleanupBox.activeTone : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.icon
                  Layout.alignment: Qt.AlignVCenter
                }

                Column {
                  Layout.fillWidth: true
                  spacing: Style.space(1)

                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    text: root.isPermanentDeleteMode ? strings.t("cleanup.deleteTitle") : strings.t("cleanup.trashTitle")
                    color: root.deleteAfter && root.isPermanentDeleteMode ? root.urgent : root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: root.deleteAfter
                    elide: Text.ElideRight
                  }

                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    text: root.isPermanentDeleteMode ? strings.t("cleanup.deleteHint") : strings.t("cleanup.trashHint")
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }

                ToggleSwitch {
                  id: cleanupSwitch
                  checked: root.deleteAfter
                  interactive: false
                  cursorRing: false
                  trackHeight: Math.max(18, Math.round(Style.spacing.controlHeight * 0.48))
                  foreground: root.foreground
                  accent: cleanupBox.activeTone
                  Layout.alignment: Qt.AlignVCenter
                }
              }

              MouseArea {
                id: cleanupMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  Store.toggleDeleteAfter()
                  if (panel.loadedContent) panel.loadedContent.forceActiveFocus()
                }
              }

              PanelToolTip {
                visible: cleanupMouse.containsMouse
                text: root.isPermanentDeleteMode ? strings.t("cleanup.tipDelete") : strings.t("cleanup.tipTrash")
              }
            }
          }

          // Active / Paused / Failed Transfer Card.
          BorderSurface {
            id: activeCard
            visible: root.activeJob !== null
            width: parent.width
            implicitHeight: activeCol.implicitHeight + Style.space(20)
            color: Style.hoverFillFor(root.foreground, root.accent)
            borderSpec: Border.controlSpec(
              root.activeJob && root.activeJob.status === "error" ? "hover-cursor" : "normal",
              root.activeJob && root.activeJob.status === "error" ? root.urgent : root.foreground,
              root.accent
            )
            radius: Style.cornerRadius

            Column {
              id: activeCol
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(10)
              spacing: Style.space(8)

              RowLayout {
                width: parent.width
                spacing: Style.space(8)

                ColumnLayout {
                  Layout.fillWidth: true
                  spacing: Style.space(2)

                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(6)

                    Text {
                      textFormat: Text.PlainText
                      Layout.fillWidth: true
                      text: root.activeJob ? root.activeJob.label : ""
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                      elide: Text.ElideRight
                    }

                    BorderSurface {
                      visible: root.activeJob && root.activeJob.deleteAfter
                      implicitWidth: activeBadgeRow.implicitWidth + Style.space(10)
                      implicitHeight: activeBadgeRow.implicitHeight + Style.space(4)
                      radius: Style.cornerRadius
                      color: Style.selectedFillFor(root.foreground, root.isPermanentDeleteMode ? root.urgent : root.accent)
                      borderSpec: Border.controlSpec("normal", root.foreground, root.isPermanentDeleteMode ? root.urgent : root.accent)

                      Row {
                        id: activeBadgeRow
                        anchors.centerIn: parent
                        spacing: Style.space(4)

                        Text {
                          textFormat: Text.PlainText
                          text: "󰆴"
                          color: root.isPermanentDeleteMode ? root.urgent : root.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }

                        Text {
                          textFormat: Text.PlainText
                          text: root.isPermanentDeleteMode ? strings.t("cleanup.badgeDelete") : strings.t("cleanup.badgeTrash")
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          font.bold: true
                        }
                      }
                    }
                  }

                  Text {
                    textFormat: Text.PlainText
                    Layout.fillWidth: true
                    text: {
                      if (!root.activeJob) return ""
                      var dest = "/" + root.jobDestinationLabel(root.activeJob) + "/"
                      var cur = root.activeJob.currentFile ? (" · " + root.activeJob.currentFile) : ""
                      return dest + cur
                    }
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideMiddle
                  }
                }

                // Pause / Resume or Retry button
                Button {
                  visible: root.activeJob && (root.activeJob.status === "scanning"
                    || root.activeJob.status === "hashing"
                    || root.activeJob.status === "uploading"
                    || root.activeJob.status === "finalizing"
                    || root.activeJob.status === "paused")
                  iconText: root.activeJob && root.activeJob.status === "paused" ? "󰐊" : "󰏤"
                  text: root.activeJob && root.activeJob.status === "paused"
                    ? strings.t("action.resume")
                    : strings.t("action.pause")
                  bordered: true
                  foreground: root.foreground
                  accent: root.accent
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  iconSize: Style.font.body
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(4)
                  onClicked: Store.togglePauseResume()
                }

                Button {
                  visible: root.activeJob && root.activeJob.status === "error"
                  iconText: "󰑐"
                  text: strings.t("action.retry")
                  bordered: true
                  foreground: root.foreground
                  accent: root.accent
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  iconSize: Style.font.body
                  horizontalPadding: Style.space(8)
                  verticalPadding: Style.space(4)
                  onClicked: if (root.activeJob) Store.retryJob(root.activeJob.id)
                }

                PanelActionButton {
                  visible: !root.activeJob || root.activeJob.status !== "cleaning"
                  iconText: "󰅖"
                  tooltipText: strings.t("action.cancel")
                  bordered: true
                  foreground: root.foreground
                  hoverColor: root.urgent
                  fontFamily: root.fontFamily
                  size: Style.space(26)
                  onClicked: if (root.activeJob) Store.cancelJob(root.activeJob.id)
                }
              }

              // Progress Bar
              Rectangle {
                width: parent.width
                height: Math.max(Style.space(5), Math.round(Style.spacing.controlHeight * 0.16))
                radius: height / 2
                color: Qt.alpha(root.foreground, 0.14)

                readonly property real progressFraction: {
                  if (!root.activeJob) return 0
                  if (root.activeJob.status === "hashing") return Math.max(0, Math.min(1, (root.activeJob.hashPct || 0) / 100))
                  return Math.max(0, Math.min(1, (root.activeJob.pct || 0) / 100))
                }

                Rectangle {
                  width: parent.progressFraction > 0 ? Math.max(parent.height, parent.width * parent.progressFraction) : 0
                  height: parent.height
                  radius: height / 2
                  color: root.activeJob && root.activeJob.status === "error"
                    ? root.urgent
                    : (root.activeJob && root.activeJob.status === "paused" ? root.dim : root.accent)

                  Behavior on width {
                    NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
                  }
                }
              }

              // Stats Row
              RowLayout {
                width: parent.width
                spacing: Style.space(8)

                Text {
                  textFormat: Text.PlainText
                  Layout.fillWidth: true
                  text: root.jobStatusText(root.activeJob)
                  color: root.activeJob && root.activeJob.status === "error" ? root.urgent : root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Text {
                  textFormat: Text.PlainText
                  visible: root.activeJob && root.activeJob.bytesTotal > 0
                  text: {
                    if (!root.activeJob || !root.activeJob.bytesTotal) return ""
                    var sizes = Store.formatBytes(root.activeJob.bytesDone) + " / " + Store.formatBytes(root.activeJob.bytesTotal)
                    var spd = Store.formatSpeed(root.activeJob.speedBps)
                    var eta = root.activeJob.eta ? (" · " + root.activeJob.eta) : ""
                    return spd ? (sizes + " · " + spd + eta) : sizes
                  }
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }

          PanelSeparator {
            foreground: root.foreground
          }

          // Queue section header + clear button.
          RowLayout {
            width: parent.width
            spacing: Style.space(8)

            PanelSectionHeader {
              Layout.fillWidth: true
              text: root.queue.length > 0
                ? strings.t("section.queue") + " · " + strings.tn("queue.count", root.queue.length).arg(Commons.I18n.formatNumber(root.queue.length))
                : strings.t("section.queue")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Button {
              visible: root.hasFinishedJobs
              iconText: "󰗩"
              text: strings.t("action.clearDone")
              foreground: root.dim
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              iconSize: Style.font.bodySmall
              horizontalPadding: Style.space(6)
              verticalPadding: Style.space(3)
              onClicked: Store.clearFinished()
            }
          }

          // Empty state
          Column {
            visible: root.queue.length === 0
            width: parent.width
            spacing: Style.space(4)

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: strings.t("empty.title")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              horizontalAlignment: Text.AlignHCenter
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: strings.t("empty.hint").arg("/" + (root.target === "shows" ? root.showsPath : root.moviesPath) + "/")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
            }
          }

          // Queue rows
          Column {
            id: queueColumn
            visible: root.queue.length > 0
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.queue

              delegate: CursorSurface {
                id: jobRow
                required property var modelData
                required property int index

                width: queueColumn.width
                hasCursor: root.cursorActive && root.queueCursorIndex === index
                foreground: root.foreground
                implicitHeight: rowLayout.implicitHeight + Style.spacing.rowPaddingX

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  onEntered: {
                    root.cursorActive = true
                    root.queueCursorIndex = jobRow.index
                  }
                }

                RowLayout {
                  id: rowLayout
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(8)
                  spacing: Style.space(8)

                  Text {
                    textFormat: Text.PlainText
                    text: root.jobRowIcon(jobRow.modelData)
                    color: {
                      var s = jobRow.modelData.status
                      if (s === "error") return root.urgent
                      if (s === "done") return (jobRow.modelData.cleanupStatus === "skipped" || jobRow.modelData.cleanupStatus === "error") ? root.urgent : root.accent
                      if (s === "uploading" || s === "hashing" || s === "finalizing" || s === "verifying" || s === "cleaning") return root.accent
                      return root.foreground
                    }
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.icon
                    Layout.alignment: Qt.AlignVCenter
                  }

                  ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(1)

                    Text {
                      textFormat: Text.PlainText
                      Layout.fillWidth: true
                      text: jobRow.modelData.label
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      elide: Text.ElideRight
                    }

                    Text {
                      textFormat: Text.PlainText
                      Layout.fillWidth: true
                      text: "/" + root.jobDestinationLabel(jobRow.modelData) + "/ · " + root.jobStatusText(jobRow.modelData)
                      color: (jobRow.modelData.status === "error"
                        || jobRow.modelData.cleanupStatus === "skipped"
                        || jobRow.modelData.cleanupStatus === "error") ? root.urgent : root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }
                  }

                  Text {
                    visible: jobRow.modelData.deleteAfter && jobRow.modelData.status !== "done"
                    textFormat: Text.PlainText
                    text: "󰆴"
                    color: root.isPermanentDeleteMode ? root.urgent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    Layout.alignment: Qt.AlignVCenter
                  }

                  PanelActionButton {
                    visible: jobRow.modelData.status === "error"
                    iconText: "󰑐"
                    tooltipText: strings.t("action.retry")
                    foreground: root.foreground
                    hoverColor: root.accent
                    fontFamily: root.fontFamily
                    onClicked: Store.retryJob(jobRow.modelData.id)
                  }

                  PanelActionButton {
                    visible: jobRow.modelData.status !== "cleaning"
                    iconText: "󰅖"
                    tooltipText: jobRow.modelData.status === "done" || jobRow.modelData.status === "error"
                      ? strings.t("action.remove")
                      : strings.t("action.cancel")
                    foreground: root.dim
                    hoverColor: root.urgent
                    fontFamily: root.fontFamily
                    onClicked: Store.cancelJob(jobRow.modelData.id)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
