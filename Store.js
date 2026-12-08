.pragma library

// Shared queue, settings, and active upload state across every bar monitor
// instance of joseph.copyparty so only one leader runs processes.

var listeners = []
var leader = null
var nextJobId = 1

var THREAD_PRESETS = [2, 4, 6, 8]

var state = {
  target: "movies",
  folderMode: "root",
  subfolder: "",
  movieFolders: [],
  showFolders: [],
  threads: 4,
  deleteAfter: false,
  defaultDeleteAfterUpload: false,
  rememberDeleteToggle: false,
  picking: false,
  runningJobId: 0,
  paused: false,
  queue: []
}

function cloneQueue(q) {
  var out = []
  for (var i = 0; i < q.length; i++) {
    var j = q[i]
    out.push({
      id: j.id,
      paths: j.paths.slice(),
      label: j.label,
      isFolderBatch: j.isFolderBatch,
      itemCount: j.itemCount,
      target: j.target,
      subfolder: j.subfolder,
      deleteAfter: Boolean(j.deleteAfter),
      cleanupStatus: j.cleanupStatus || "none",
      cleanupError: j.cleanupError || "",
      status: j.status,
      pct: j.pct,
      hashPct: j.hashPct,
      speedBps: j.speedBps,
      eta: j.eta,
      bytesDone: j.bytesDone,
      bytesTotal: j.bytesTotal,
      filesDone: j.filesDone,
      filesTotal: j.filesTotal,
      currentFile: j.currentFile,
      error: j.error
    })
  }
  return out
}

function snapshot() {
  return {
    target: state.target,
    folderMode: state.folderMode,
    subfolder: state.subfolder,
    movieFolders: state.movieFolders.slice(),
    showFolders: state.showFolders.slice(),
    threads: state.threads,
    deleteAfter: state.deleteAfter,
    picking: state.picking,
    runningJobId: state.runningJobId,
    paused: state.paused,
    queue: cloneQueue(state.queue)
  }
}

function register(panel) {
  if (listeners.indexOf(panel) < 0) listeners.push(panel)
  if (!leader) leader = panel
  panel.syncFromStore(snapshot())
}

function unregister(panel) {
  listeners = listeners.filter(function(p) { return p !== panel })
  if (leader === panel) {
    leader = listeners.length > 0 ? listeners[0] : null
  }
}

function broadcast() {
  var snap = snapshot()
  for (var i = 0; i < listeners.length; i++) {
    if (listeners[i]) listeners[i].syncFromStore(snap)
  }
}

function persistState() {
  if (leader && typeof leader.savePersistedState === "function") {
    var obj = {
      target: state.target,
      folderMode: state.folderMode,
      subfolder: state.subfolder,
      threads: state.threads
    }
    if (state.rememberDeleteToggle) {
      obj.deleteAfter = Boolean(state.deleteAfter)
    }
    leader.savePersistedState(obj)
  }
}

function loadPersistedState(data, defaultThreads, defaultDeleteAfter, rememberDeleteToggle) {
  state.defaultDeleteAfterUpload = Boolean(defaultDeleteAfter)
  state.rememberDeleteToggle = Boolean(rememberDeleteToggle)

  if (!data || typeof data !== "object") {
    state.threads = clampThreads(defaultThreads || 4)
    state.deleteAfter = state.defaultDeleteAfterUpload
    broadcast()
    return
  }
  if (data.target === "movies" || data.target === "shows") state.target = data.target
  if (typeof data.threads === "number" && isFinite(data.threads)) state.threads = clampThreads(data.threads)
  else state.threads = clampThreads(defaultThreads || 4)
  if (typeof data.subfolder === "string") state.subfolder = cleanSubfolder(data.subfolder)
  if (data.folderMode === "new" || data.folderMode === "existing" || data.folderMode === "root") {
    state.folderMode = data.folderMode
  } else {
    state.folderMode = state.subfolder ? "existing" : "root"
  }
  if (state.folderMode === "root") state.subfolder = ""
  if (state.rememberDeleteToggle && typeof data.deleteAfter === "boolean") {
    state.deleteAfter = data.deleteAfter
  } else {
    state.deleteAfter = state.defaultDeleteAfterUpload
  }
  broadcast()
}

function syncDeleteSettings(defaultDeleteAfter, rememberDeleteToggle) {
  var prevRemember = state.rememberDeleteToggle
  state.defaultDeleteAfterUpload = Boolean(defaultDeleteAfter)
  state.rememberDeleteToggle = Boolean(rememberDeleteToggle)
  if (prevRemember && !state.rememberDeleteToggle) {
    persistState()
  }
}

function clampThreads(n) {
  var num = Number(n)
  var v = isFinite(num) ? Math.round(num) : 4
  if (v < 1) v = 1
  if (v > 12) v = 12
  return v
}

function cleanSubfolder(raw) {
  var parts = String(raw || "").replace(/\\/g, "/").split("/")
  var clean = []
  for (var i = 0; i < parts.length; i++) {
    var seg = parts[i].trim()
    if (!seg || seg === "." || seg === "..") continue
    clean.push(seg)
  }
  return clean.join("/")
}

function sanitizeText(raw) {
  return String(raw || "")
    .replace(/[<>&]/g, " ")
    .replace(/[\r\n\t]+/g, " ")
    .replace(/\s+/g, " ")
    .trim()
}

function setTarget(target) {
  if (target !== "movies" && target !== "shows") return
  if (state.target === target) return
  state.target = target
  // Reset subfolder choice when switching between Movies and Shows so a
  // show folder is never accidentally reused for a movie upload.
  state.folderMode = "root"
  state.subfolder = ""
  broadcast()
  persistState()
}

function setFolderChoice(choice) {
  var val = String(choice || "__root__")
  if (val === "__root__") {
    state.folderMode = "root"
    state.subfolder = ""
  } else if (val === "__new__") {
    state.folderMode = "new"
    state.subfolder = ""
  } else {
    var clean = cleanSubfolder(val)
    state.folderMode = clean ? "existing" : "root"
    state.subfolder = clean
  }
  broadcast()
  persistState()
}

function setFolders(moviesList, showsList) {
  state.movieFolders = Array.isArray(moviesList) ? moviesList.slice() : []
  state.showFolders = Array.isArray(showsList) ? showsList.slice() : []
  broadcast()
}

function setSubfolder(raw, commit) {
  var next = commit ? cleanSubfolder(raw) : String(raw || "").replace(/\\/g, "/")
  state.folderMode = "new"
  if (state.subfolder === next) return
  state.subfolder = next
  broadcast()
  if (commit) persistState()
}

function setThreads(n) {
  var next = clampThreads(n)
  if (state.threads === next) return
  state.threads = next
  broadcast()
  persistState()
}

function cycleThreads() {
  var cur = state.threads
  for (var i = 0; i < THREAD_PRESETS.length; i++) {
    if (THREAD_PRESETS[i] > cur) {
      setThreads(THREAD_PRESETS[i])
      return
    }
  }
  setThreads(THREAD_PRESETS[0])
}

function stepThreads(delta) {
  setThreads(state.threads + (delta > 0 ? 1 : -1))
}

function setPicking(active) {
  state.picking = Boolean(active)
  broadcast()
}

function setDeleteAfter(active) {
  var next = Boolean(active)
  if (state.deleteAfter === next) return
  state.deleteAfter = next
  broadcast()
  if (state.rememberDeleteToggle) persistState()
}

function toggleDeleteAfter() {
  setDeleteAfter(!state.deleteAfter)
}

function basename(path) {
  var s = String(path || "").replace(/\/+$/, "")
  var idx = s.lastIndexOf("/")
  return idx >= 0 ? s.slice(idx + 1) : s
}

function dirname(path) {
  var s = String(path || "").replace(/\/+$/, "")
  var idx = s.lastIndexOf("/")
  return idx > 0 ? s.slice(0, idx) : ""
}

function makeBatchLabel(paths) {
  if (!paths || paths.length === 0) return ""
  var first = basename(paths[0])
  if (paths.length === 1) return first
  return first + " +" + String(paths.length - 1)
}

function enqueueBatch(paths, isFolderBatch) {
  if (!paths || paths.length === 0) return
  var cleaned = []
  for (var i = 0; i < paths.length; i++) {
    var p = String(paths[i] || "").trim()
    if (p) cleaned.push(p)
  }
  if (cleaned.length === 0) return

  // Keep folders separate if multiple folders were selected so each folder gets
  // its own queue entry (pause/cancel/progress per movie or show folder),
  // whereas multi-file episode picks stay grouped as one batch.
  var cleanSub = cleanSubfolder(state.subfolder)
  if (cleanSub !== state.subfolder) state.subfolder = cleanSub
  if (state.folderMode === "new" && cleanSub === "") state.folderMode = "root"
  if (isFolderBatch) {
    for (var f = 0; f < cleaned.length; f++) {
      state.queue.push({
        id: nextJobId++,
        paths: [cleaned[f]],
        label: basename(cleaned[f]),
        isFolderBatch: true,
        itemCount: 1,
        target: state.target,
        subfolder: cleanSub,
        deleteAfter: Boolean(state.deleteAfter),
        cleanupStatus: "none",
        cleanupError: "",
        status: "queued",
        pct: 0,
        hashPct: 0,
        speedBps: 0,
        eta: "",
        bytesDone: 0,
        bytesTotal: 0,
        filesDone: 0,
        filesTotal: 0,
        currentFile: "",
        error: ""
      })
    }
  } else {
    state.queue.push({
      id: nextJobId++,
      paths: cleaned,
      label: makeBatchLabel(cleaned),
      isFolderBatch: false,
      itemCount: cleaned.length,
      target: state.target,
      subfolder: cleanSub,
      deleteAfter: Boolean(state.deleteAfter),
      cleanupStatus: "none",
      cleanupError: "",
      status: "queued",
      pct: 0,
      hashPct: 0,
      speedBps: 0,
      eta: "",
      bytesDone: 0,
      bytesTotal: 0,
      filesDone: 0,
      filesTotal: cleaned.length,
      currentFile: "",
      error: ""
    })
  }

  persistState()
  broadcast()
  maybeStartNext()
}

function findJobIndex(jobId) {
  for (var i = 0; i < state.queue.length; i++) {
    if (state.queue[i].id === jobId) return i
  }
  return -1
}

function findActiveOrPausedJob() {
  for (var i = 0; i < state.queue.length; i++) {
    var s = state.queue[i].status
    if (s === "scanning" || s === "hashing" || s === "uploading" || s === "finalizing" || s === "paused") {
      return state.queue[i]
    }
  }
  return null
}

function maybeStartNext() {
  if (!leader || state.runningJobId !== 0 || state.paused) return
  for (var i = 0; i < state.queue.length; i++) {
    if (state.queue[i].status === "queued") {
      var job = state.queue[i]
      state.runningJobId = job.id
      job.status = "scanning"
      job.error = ""
      broadcast()
      leader.startUploadJob(job)
      return
    }
  }
}

function togglePauseResume() {
  if (!leader) return
  if (state.runningJobId !== 0) {
    var idx = findJobIndex(state.runningJobId)
    state.paused = true
    if (idx >= 0) {
      state.queue[idx].status = "paused"
      state.queue[idx].speedBps = 0
      state.queue[idx].eta = ""
    }
    var stoppingId = state.runningJobId
    state.runningJobId = 0
    broadcast()
    leader.stopUploadJob(stoppingId)
    return
  }

  // Resume a paused job if one exists.
  state.paused = false
  for (var i = 0; i < state.queue.length; i++) {
    if (state.queue[i].status === "paused") {
      state.queue[i].status = "queued"
      break
    }
  }
  broadcast()
  maybeStartNext()
}

function cancelJob(jobId) {
  var idx = findJobIndex(jobId)
  if (idx < 0) return

  if (state.runningJobId === jobId) {
    state.runningJobId = 0
    state.paused = false
    state.queue.splice(idx, 1)
    broadcast()
    if (leader) leader.stopUploadJob(jobId)
    maybeStartNext()
    return
  }

  var wasPaused = state.queue[idx].status === "paused"
  state.queue.splice(idx, 1)
  if (wasPaused) state.paused = false
  broadcast()
  maybeStartNext()
}

function retryJob(jobId) {
  var idx = findJobIndex(jobId)
  if (idx < 0) return
  var j = state.queue[idx]
  j.status = "queued"
  j.error = ""
  j.cleanupStatus = "none"
  j.cleanupError = ""
  j.pct = 0
  j.hashPct = 0
  j.speedBps = 0
  j.eta = ""
  state.paused = false
  broadcast()
  maybeStartNext()
}

function clearFinished() {
  state.queue = state.queue.filter(function(j) {
    return j.status !== "done" && j.status !== "error"
  })
  broadcast()
}

function handleJobEvent(jobId, ev) {
  if (!ev || typeof ev !== "object") return
  var idx = findJobIndex(jobId)
  if (idx < 0) return
  var job = state.queue[idx]

  // Ignore late progress events after the user paused/canceled this job.
  if (state.runningJobId !== jobId) return

  if (ev.type === "started") {
    job.status = "scanning"
    job.filesTotal = Number(ev.files_total || job.filesTotal || 0)
    job.bytesTotal = Number(ev.bytes_total || 0)
    broadcast()
  } else if (ev.type === "progress") {
    job.status = String(ev.phase || "uploading")
    job.pct = Number(ev.pct || 0)
    job.hashPct = Number(ev.hash_pct || 0)
    job.speedBps = Number(ev.speed_bps || 0)
    job.eta = String(ev.eta || "")
    job.bytesDone = Number(ev.bytes_done || 0)
    job.bytesTotal = Number(ev.bytes_total || job.bytesTotal || 0)
    job.filesDone = Number(ev.files_done || 0)
    job.filesTotal = Number(ev.files_total || job.filesTotal || 0)
    job.currentFile = String(ev.current_file || "")
    broadcast()
  } else if (ev.type === "done") {
    job.status = "done"
    job.pct = 100
    job.hashPct = 100
    job.speedBps = 0
    job.eta = ""
    job.bytesDone = job.bytesTotal
    job.filesDone = job.filesTotal
    job.cleanupStatus = String(ev.cleanup_status || "none")
    job.cleanupError = sanitizeText(ev.cleanup_error || "")
    state.runningJobId = 0
    broadcast()
    if (leader) leader.notifyJobDone(job)
    maybeStartNext()
  } else if (ev.type === "error") {
    job.status = "error"
    job.speedBps = 0
    job.eta = ""
    job.error = sanitizeText(ev.message || "Upload failed")
    state.runningJobId = 0
    broadcast()
    if (leader) leader.notifyJobError(job)
    maybeStartNext()
  }
}

function handleJobExited(jobId, exitCode) {
  if (state.runningJobId !== jobId) return
  var idx = findJobIndex(jobId)
  state.runningJobId = 0
  if (idx >= 0) {
    var job = state.queue[idx]
    if (job.status !== "done" && job.status !== "error" && job.status !== "paused") {
      if (exitCode === 0) {
        job.status = "done"
        job.pct = 100
        job.speedBps = 0
        job.eta = ""
        if (leader) leader.notifyJobDone(job)
      } else {
        job.status = "error"
        job.speedBps = 0
        job.eta = ""
        job.error = job.error || ("Upload stopped (exit " + String(exitCode) + ")")
        if (leader) leader.notifyJobError(job)
      }
    }
  }
  broadcast()
  maybeStartNext()
}

function formatBytes(bytes) {
  var b = Number(bytes) || 0
  if (b <= 0) return "0 B"
  var units = ["B", "KB", "MB", "GB", "TB"]
  var idx = 0
  while (b >= 1024 && idx < units.length - 1) {
    b /= 1024
    idx++
  }
  return (idx === 0 ? String(Math.round(b)) : b.toFixed(b >= 10 ? 1 : 2)) + " " + units[idx]
}

function formatSpeed(bps) {
  var b = Number(bps) || 0
  if (b <= 0) return ""
  return formatBytes(b) + "/s"
}
