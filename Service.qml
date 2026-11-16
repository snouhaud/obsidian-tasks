import QtQuick
import Quickshell
import Quickshell.Io

// Runs tasks.py (argv only, never a shell string) and keeps the validated,
// bounded list of tasks. Edits go through the same helper, one at a time,
// and are followed by a rescan.
Item {
  id: root

  property var settings: ({})

  property bool loaded: false
  property var tasks: []
  property var statuses: []
  property string globalFilter: ""
  property bool advancedUri: false
  property bool truncated: false
  property string vaultName: ""
  property string today: ""
  property bool includeDone: false
  property string lastError: ""
  property string lastErrorDetail: ""
  // A one-off message after an edit ("added to Inbox.md", "stale"...).
  property string notice: ""
  property double scannedAt: 0

  // For the settings screen: the vault's notes and folders with their number
  // of open tasks, and the settings saved but not yet back from shell.json.
  property var notes: []
  property var folders: []
  property bool notesLoaded: false
  property var overrides: ({})
  property var saveQueue: []
  property string saveError: ""
  readonly property string widgetId: "io.github.snouhaud.tasks"

  readonly property bool busy: scanProcess.running || editProcess.running
  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("tasks.py")).replace(/^file:\/\//, ""))
  readonly property string home: Quickshell.env("HOME") || ""
  readonly property string configHome: Quickshell.env("XDG_CONFIG_HOME") || (home + "/.config")

  readonly property string vaultSetting: String(setting("vaultPath", "")).trim()
  readonly property string vaultPath: expand(vaultSetting !== "" ? vaultSetting : lastOpenVault)
  readonly property string paths: String(setting("paths", "")).substring(0, 2000)
  readonly property string inboxNote: String(setting("inboxNote", "Inbox.md")).trim().substring(0, 300) || "Inbox.md"
  readonly property bool useGlobalFilter: setting("useGlobalFilter", true) !== false
  readonly property int refreshMinutes: intSetting("refreshMinutes", 5, 1, 120)

  // The vault Obsidian has open (or opened last), from its own config.
  readonly property string lastOpenVault: {
    var data = null
    try { data = JSON.parse(obsidianConfig.text() || "{}") } catch (e) { data = null }
    var vaults = data && data.vaults && typeof data.vaults === "object" ? data.vaults : {}
    var best = ""
    var bestTs = -1
    for (var id in vaults) {
      var v = vaults[id]
      if (!v || typeof v.path !== "string") continue
      var ts = v.open === true ? Number.MAX_VALUE : Number(v.ts) || 0
      if (ts > bestTs) { best = v.path; bestTs = ts }
    }
    return best
  }

  function expand(p) {
    var s = String(p || "")
    if (s === "~" || s.indexOf("~/") === 0) s = home + s.substring(1)
    return s
  }

  function setting(name, fallback) {
    if (overrides && overrides[name] !== undefined) return overrides[name]
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    return Math.max(min, Math.min(max, n))
  }

  function clip(value, limit) {
    return String(value === undefined || value === null ? "" : value).replace(/[\u0000-\u001f\u007f]+/g, " ").substring(0, limit)
  }

  function isoDate(value) {
    var s = String(value || "")
    return /^\d{4}-\d{2}-\d{2}$/.test(s) ? s : ""
  }

  function setError(code, detail) {
    lastError = String(code || "")
    lastErrorDetail = clip(detail, 200).trim()
  }

  function parseLine(raw) {
    try {
      var text = String(raw || "").trim()
      if (text.length > 0 && text.length < 8000000) return JSON.parse(text.split("\n").pop())
    } catch (e) {}
    return null
  }

  // ------------------------------------------------------------ status helpers

  function statusInfo(symbol) {
    for (var i = 0; i < statuses.length; i++) if (statuses[i].symbol === symbol) return statuses[i]
    return null
  }

  function nextSymbol(symbol) {
    var s = statusInfo(symbol)
    return s ? s.next : (symbol === " " ? "x" : " ")
  }

  // The vault's first status of a type ("DONE" -> "x"), with Tasks' defaults.
  function symbolFor(type) {
    for (var i = 0; i < statuses.length; i++) if (statuses[i].type === type) return statuses[i].symbol
    return { TODO: " ", DONE: "x", IN_PROGRESS: "/", CANCELLED: "-" }[type] || ""
  }

  // ------------------------------------------------------------ commands

  function refresh() {
    if (vaultPath === "") { loaded = true; tasks = []; setError("noVault", ""); return }
    if (scanProcess.running) { rescanQueued = true; return }
    var cmd = ["python3", "-I", helperPath, "scan", vaultPath, "--paths", paths]
    if (!useGlobalFilter) cmd.push("--no-global-filter")
    if (includeDone) cmd.push("--done")
    scanProcess.command = cmd
    scanProcess.running = true
  }
  property bool rescanQueued: false

  function setStatus(task, symbol) {
    if (!task || editProcess.running || typeof symbol !== "string" || symbol.length !== 1) return
    if (symbol === task.status) return
    notice = ""
    // Task text goes over stdin, never argv (argv is readable in /proc).
    editProcess.payload = JSON.stringify({ expected: task.raw })
    editProcess.command = ["python3", "-I", helperPath, "set", vaultPath, task.file, String(task.line), symbol]
    editProcess.running = true
  }

  function add(text) {
    var t = String(text || "").trim()
    if (t === "" || editProcess.running) return false
    notice = ""
    editProcess.payload = JSON.stringify({ text: t.substring(0, 500) })
    editProcess.command = ["python3", "-I", helperPath, "add", vaultPath, inboxNote]
    editProcess.running = true
    return true
  }

  function openInObsidian(task) {
    var vault = vaultPath.replace(/\/+$/, "").split("/").pop()
    if (vault === "") return
    var url
    if (task && advancedUri)
      url = "obsidian://adv-uri?vault=" + encodeURIComponent(vault) + "&filepath=" + encodeURIComponent(task.file) + "&line=" + task.line
    else if (task)
      url = "obsidian://open?vault=" + encodeURIComponent(vault) + "&file=" + encodeURIComponent(task.file)
    else
      url = "obsidian://open?vault=" + encodeURIComponent(vault)
    Quickshell.execDetached(["xdg-open", url])
  }

  // ------------------------------------------------------------ settings

  function listNotes() {
    if (vaultPath === "" || notesProcess.running) return
    var cmd = ["python3", "-I", helperPath, "notes", vaultPath]
    if (!useGlobalFilter) cmd.push("--no-global-filter")
    notesProcess.command = cmd
    notesProcess.running = true
  }

  function applyNotes(raw) {
    var obj = parseLine(raw)
    notesLoaded = true
    if (!obj || obj.ok !== true) { notes = []; folders = []; return }
    function clean(list) {
      var out = []
      var src = Array.isArray(list) ? list.slice(0, 5000) : []
      for (var i = 0; i < src.length; i++) {
        var n = src[i]
        if (!n || typeof n.path !== "string" || n.path === "") continue
        var c = parseInt(n.tasks, 10)
        out.push({ path: clip(n.path, 500), tasks: isFinite(c) ? Math.max(0, c) : 0 })
      }
      return out
    }
    notes = clean(obj.notes)
    folders = clean(obj.folders)
  }

  // Writes one setting of this widget to shell.json through `omarchy-bar set`
  // (argv only). The value shows at once; shell.json catches up on reload.
  function saveSetting(key, value) {
    var next = {}
    for (var k in overrides) next[k] = overrides[k]
    next[key] = value
    overrides = next
    var isJson = typeof value !== "string"
    var cmd = ["omarchy-bar", "set", widgetId, key, isJson ? JSON.stringify(value) : String(value)]
    if (isJson) cmd.push("--json")
    saveQueue = saveQueue.concat([cmd])
    saveError = ""
    runSaveQueue()
  }

  function runSaveQueue() {
    if (saveProcess.running || saveQueue.length === 0) return
    saveProcess.command = saveQueue[0]
    saveQueue = saveQueue.slice(1)
    saveProcess.running = true
  }

  // Drops the pending values shell.json now holds, so a later hand edit of
  // shell.json is never masked.
  function pruneOverrides() {
    if (Object.keys(overrides).length === 0) return
    var next = {}
    var kept = false
    for (var k in overrides) {
      var saved = settings ? settings[k] : undefined
      if (JSON.stringify(saved) !== JSON.stringify(overrides[k])) { next[k] = overrides[k]; kept = true }
    }
    overrides = kept ? next : ({})
  }

  onSettingsChanged: pruneOverrides()

  // ------------------------------------------------------------ results

  function applyScan(raw) {
    var obj = parseLine(raw)
    loaded = true
    if (!obj || typeof obj !== "object") { setError("helperFailed", ""); return }
    if (obj.ok !== true) { setError(obj.error, obj.detail); tasks = []; return }

    var cfg = obj.config && typeof obj.config === "object" ? obj.config : {}
    var st = []
    var list = Array.isArray(cfg.statuses) ? cfg.statuses.slice(0, 30) : []
    for (var s = 0; s < list.length; s++) {
      var x = list[s]
      if (!x || typeof x.symbol !== "string" || x.symbol.length !== 1) continue
      st.push({
        symbol: x.symbol,
        name: clip(x.name, 40),
        next: typeof x.next === "string" && x.next.length === 1 ? x.next : "x",
        type: ["TODO", "DONE", "IN_PROGRESS", "CANCELLED", "NON_TASK", "ON_HOLD"].indexOf(x.type) !== -1 ? x.type : "TODO"
      })
    }
    statuses = st
    globalFilter = clip(cfg.globalFilter, 100)
    advancedUri = cfg.advancedUri === true

    var raws = Array.isArray(obj.tasks) ? obj.tasks.slice(0, 2000) : []
    var clean = []
    for (var i = 0; i < raws.length; i++) {
      var t = raws[i]
      if (!t || typeof t.file !== "string" || typeof t.raw !== "string") continue
      var line = parseInt(t.line, 10)
      if (!(line > 0)) continue
      var prio = parseInt(t.priority, 10)
      clean.push({
        key: t.file + ":" + line,
        file: t.file.substring(0, 500),
        line: line,
        raw: t.raw.substring(0, 2000),
        status: typeof t.status === "string" && t.status.length === 1 ? t.status : " ",
        statusType: typeof t.statusType === "string" ? t.statusType : "TODO",
        description: clip(t.description, 500),
        tags: Array.isArray(t.tags) ? t.tags.slice(0, 20).map(function(g) { return clip(g, 60) }) : [],
        priority: isFinite(prio) ? Math.max(0, Math.min(5, prio)) : 2,
        recurring: t.recurring === true,
        due: isoDate(t.due),
        scheduled: isoDate(t.scheduled),
        start: isoDate(t.start),
        done: isoDate(t.done),
        cancelled: isoDate(t.cancelled)
      })
    }
    tasks = clean
    truncated = obj.truncated === true
    vaultName = clip(obj.vault, 80)
    today = isoDate(obj.today)
    scannedAt = Date.now()
    setError("", "")
  }

  function applyEdit(raw) {
    var obj = parseLine(raw)
    if (!obj || typeof obj !== "object") { setError("helperFailed", ""); refresh(); return }
    if (obj.ok === true) {
      setError("", "")
      if (editKind === "add") notice = "added:" + clip(obj.file, 200)
    } else if (obj.error === "stale" || obj.error === "recurring") {
      notice = obj.error
    } else {
      setError(obj.error, obj.detail)
    }
    refresh()
  }

  readonly property string editKind: editProcess.command.length > 3 ? String(editProcess.command[3]) : ""

  onPathsChanged: Qt.callLater(refresh)
  onUseGlobalFilterChanged: {
    Qt.callLater(refresh)
    if (notesLoaded) Qt.callLater(listNotes)
  }
  onIncludeDoneChanged: Qt.callLater(refresh)
  onVaultPathChanged: {
    notes = []; folders = []; notesLoaded = false
    Qt.callLater(refresh)
  }

  Timer {
    interval: root.refreshMinutes * 60000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  FileView {
    id: obsidianConfig
    path: root.configHome + "/obsidian/obsidian.json"
    watchChanges: true
    printErrors: false
    blockLoading: true
    onFileChanged: reload()
  }

  Process {
    id: scanProcess
    running: false
    command: []
    stdout: StdioCollector { id: scanOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) root.applyScan(scanOut.text)
      else { root.loaded = true; root.setError("helperFailed", "exit " + exitCode) }
      if (root.rescanQueued) { root.rescanQueued = false; Qt.callLater(root.refresh) }
    }
  }

  Process {
    id: editProcess
    // One JSON line for the helper's stdin, written once it has started.
    property string payload: ""
    running: false
    command: []
    stdinEnabled: true
    stdout: StdioCollector { id: editOut; waitForEnd: true }
    onStarted: {
      write(payload + "\n")
      payload = ""
    }
    onExited: function(exitCode) {
      if (exitCode === 0) root.applyEdit(editOut.text)
      else { root.setError("helperFailed", "exit " + exitCode); root.refresh() }
    }
  }

  Process {
    id: notesProcess
    running: false
    command: []
    stdout: StdioCollector { id: notesOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) root.applyNotes(notesOut.text)
      else root.notesLoaded = true
    }
  }

  Process {
    id: saveProcess
    running: false
    command: []
    stderr: StdioCollector { id: saveErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        // Not saved: show the value shell.json really has.
        root.saveError = root.clip(saveErr.text, 200).trim() || ("exit " + exitCode)
        var next = {}
        for (var k in root.overrides) if (k !== String(saveProcess.command[3])) next[k] = root.overrides[k]
        root.overrides = next
      }
      root.pruneOverrides()
      root.runSaveQueue()
    }
  }
}
