import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar widget: how many tasks are due and, on click or from a key binding, the
// list of open tasks grouped by date, with status changes and a quick-add line.
Panel {
  id: root
  moduleName: "io.github.snouhaud.tasks"
  ipcTarget: "io.github.snouhaud.tasks"
  manageIpc: false

  readonly property Item content: panel.loadedContent
  readonly property Item panelFlick: content ? content.panelFlick : null

  property bool cursorActive: false
  property int cursorPos: 0
  property string filterText: ""
  // The settings screen replaces the list while true.
  property bool settingsMode: false
  // Set by the "addPrompt" IPC call: focus the add line once the panel is up.
  property bool wantAdd: false

  // A task's menu (click on the task outside its checkbox): the task, where
  // the menu sits in the panel, and the lit row for the keyboard.
  property var menuTask: null
  property real menuX: 0
  property real menuY: 0
  property int menuIndex: 0
  readonly property var menuItems: menuTask ? taskMenuItems(menuTask) : []

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)
  readonly property string barShows: String(svc.setting("barShows", "Task"))
  readonly property int barTextLength: svc.intSetting("barTextLength", 30, 4, 120)

  // Nerd Font (Material Design) glyphs.
  readonly property string glyphList: String.fromCodePoint(0xF0756)       // format-list-checks
  readonly property string glyphTodo: String.fromCodePoint(0xF0131)       // checkbox-blank-outline
  readonly property string glyphDone: String.fromCodePoint(0xF0135)       // checkbox-marked-outline
  readonly property string glyphProgress: String.fromCodePoint(0xF0856)   // checkbox-intermediate
  readonly property string glyphCancelled: String.fromCodePoint(0xF0157)  // close-box-outline
  readonly property string glyphOther: String.fromCodePoint(0xF06F2)      // minus-box-outline
  readonly property string glyphPlus: String.fromCodePoint(0xF0415)       // plus
  readonly property string glyphFilter: String.fromCodePoint(0xF0349)     // magnify
  readonly property string glyphRefresh: String.fromCodePoint(0xF0450)    // refresh
  readonly property string glyphOpen: String.fromCodePoint(0xF03CC)       // open-in-new
  readonly property string glyphAlert: String.fromCodePoint(0xF002A)      // alert-outline
  readonly property string glyphRepeat: String.fromCodePoint(0xF0456)     // repeat
  readonly property string glyphSettings: String.fromCodePoint(0xF0493)   // cog

  Strings { id: strings; directory: Qt.resolvedUrl("i18n") }
  readonly property var catalog: strings
  readonly property var service: svc

  Service {
    id: svc
    settings: root.settings
  }

  // ---------------------------------------------------------------- grouping

  function isOpen(t) { return t.statusType !== "DONE" && t.statusType !== "CANCELLED" && t.statusType !== "NON_TASK" }
  function dateOf(t) { return t.due || t.scheduled }

  function matchesFilter(t, words) {
    if (words.length === 0) return true
    var hay = (t.description + " " + t.tags.join(" ") + " " + t.file).toLowerCase()
    for (var i = 0; i < words.length; i++) if (hay.indexOf(words[i]) === -1) return false
    return true
  }

  // Date, then priority, in-progress first, then by name.
  function taskOrder(a, b) {
    var da = dateOf(a) || "9999", db = dateOf(b) || "9999"
    if (da !== db) return da < db ? -1 : 1
    if (a.priority !== b.priority) return b.priority - a.priority
    var pa = a.statusType === "IN_PROGRESS" ? 0 : 1, pb = b.statusType === "IN_PROGRESS" ? 0 : 1
    if (pa !== pb) return pa - pb
    return a.description.localeCompare(b.description)
  }

  // Open tasks overdue or due today, most urgent first; for the bar, so the
  // popup's filter does not apply.
  readonly property var dueTasks: {
    var today = svc.today
    var out = []
    if (today === "") return out
    for (var i = 0; i < svc.tasks.length; i++) {
      var t = svc.tasks[i]
      var d = dateOf(t)
      if (isOpen(t) && d !== "" && d <= today) out.push(t)
    }
    out.sort(taskOrder)
    return out
  }

  readonly property var filterWords: filterText.toLowerCase().split(/\s+/).filter(function(w) { return w !== "" })

  // [{ id, title, tasks }] in display order; empty groups are left out.
  readonly property var groups: {
    var today = svc.today
    var buckets = { overdue: [], today: [], upcoming: [], noDate: [], done: [] }
    for (var i = 0; i < svc.tasks.length; i++) {
      var t = svc.tasks[i]
      if (!matchesFilter(t, filterWords)) continue
      if (!isOpen(t)) { buckets.done.push(t); continue }
      var d = dateOf(t)
      if (d === "") buckets.noDate.push(t)
      else if (today !== "" && d < today) buckets.overdue.push(t)
      else if (d === today) buckets.today.push(t)
      else buckets.upcoming.push(t)
    }
    var out = []
    var ids = ["overdue", "today", "upcoming", "noDate", "done"]
    for (var k = 0; k < ids.length; k++) {
      var list = buckets[ids[k]]
      if (list.length === 0) continue
      list.sort(ids[k] === "done" ? function(a, b) { return (b.done || b.cancelled) < (a.done || a.cancelled) ? -1 : 1 } : taskOrder)
      out.push({ id: ids[k], tasks: list })
    }
    return out
  }

  readonly property var flatTasks: {
    var out = []
    for (var i = 0; i < groups.length; i++) out = out.concat(groups[i].tasks)
    return out
  }

  function groupOffset(index) {
    var n = 0
    for (var i = 0; i < index; i++) n += groups[i].tasks.length
    return n
  }

  readonly property var counts: {
    var c = { overdue: 0, today: 0, open: 0 }
    var today = svc.today
    for (var i = 0; i < svc.tasks.length; i++) {
      var t = svc.tasks[i]
      if (!isOpen(t)) continue
      c.open++
      var d = dateOf(t)
      if (d === "" || today === "") continue
      if (d < today) c.overdue++
      else if (d === today) c.today++
    }
    return c
  }

  // ---------------------------------------------------------------- text

  function relativeDate(iso) {
    if (iso === "" || svc.today === "") return iso
    var a = new Date(iso + "T00:00:00"), b = new Date(svc.today + "T00:00:00")
    var days = Math.round((a - b) / 86400000)
    if (days === 0) return strings.t("date.today")
    if (days === 1) return strings.t("date.tomorrow")
    if (days === -1) return strings.t("date.yesterday")
    var sameYear = a.getFullYear() === b.getFullYear()
    return a.toLocaleDateString(formatLocale, Math.abs(days) < 7 ? "dddd" : sameYear ? "d MMM" : "d MMM yyyy")
  }

  function subtitle(t) {
    var parts = []
    if (t.done) parts.push(strings.t("date.done").arg(relativeDate(t.done)))
    else if (t.due) parts.push(strings.t("date.due").arg(relativeDate(t.due)))
    else if (t.scheduled) parts.push(strings.t("date.scheduled").arg(relativeDate(t.scheduled)))
    if (t.start && t.start > svc.today) parts.push(strings.t("date.starts").arg(relativeDate(t.start)))
    parts.push(t.file.replace(/\.md$/, "").split("/").pop())
    if (t.tags.length > 0) parts.push(t.tags.join(" "))
    return parts.join(" · ")
  }

  function statusGlyph(t) {
    switch (t.statusType) {
    case "DONE": return glyphDone
    case "CANCELLED": return glyphCancelled
    case "IN_PROGRESS": return glyphProgress
    case "TODO": return t.status === " " ? glyphTodo : glyphOther
    default: return glyphOther
    }
  }

  function priorityMark(p) {
    return p >= 5 ? "🔺" : p === 4 ? "⏫" : p === 3 ? "🔼" : p === 1 ? "🔽" : p === 0 ? "⏬" : ""
  }

  function groupTitle(id) { return strings.t("group." + id) }

  function heroMeta() {
    if (!svc.loaded) return strings.t("hero.loading")
    var parts = []
    if (counts.overdue > 0) parts.push(strings.tn("hero.overdue", counts.overdue).arg(Commons.I18n.formatNumber(counts.overdue)))
    if (counts.today > 0) parts.push(strings.t("hero.today").arg(Commons.I18n.formatNumber(counts.today)))
    parts.push(strings.tn("hero.open", counts.open).arg(Commons.I18n.formatNumber(counts.open)))
    return parts.join(" · ")
  }

  function noticeText() {
    var n = svc.notice
    if (n === "") return ""
    if (n.indexOf("added:") === 0) return strings.t("add.into").arg(n.substring(6))
    return strings.t(n, "")
  }

  function errorText() {
    var code = svc.lastError
    if (code === "") return ""
    var msg = strings.t("error." + code, strings.t("error.generic"))
    if (msg.indexOf("%1") !== -1) return msg.arg(svc.lastErrorDetail)
    return svc.lastErrorDetail !== "" ? msg + " — " + svc.lastErrorDetail : msg
  }

  // ---------------------------------------------------------------- bar

  readonly property int barCount: barShows === "Open" ? counts.open : barShows === "Icon" ? 0 : counts.overdue + counts.today

  function shorten(text, max) {
    var t = String(text || "")
    return t.length > max ? t.substring(0, max - 1).trim() + "…" : t
  }

  // "Task" mode: the most urgent due task, then "+N" for the others.
  readonly property string barLabel: {
    if (barShows !== "Task") return barCount > 0 ? glyphList + " " + Commons.I18n.formatNumber(barCount) : glyphList
    if (dueTasks.length === 0) return glyphList
    var more = dueTasks.length > 1 ? " +" + Commons.I18n.formatNumber(dueTasks.length - 1) : ""
    return glyphList + " " + shorten(dueTasks[0].description, barTextLength) + more
  }

  readonly property string barTooltip: {
    var due = counts.overdue + counts.today
    if (due === 0) return strings.t("bar.tooltip")
    var head = strings.tn("bar.tooltipDue", due).arg(Commons.I18n.formatNumber(due))
    if (barShows !== "Task") return head
    var lines = [head]
    for (var i = 0; i < Math.min(5, dueTasks.length); i++) lines.push("• " + shorten(dueTasks[i].description, 80))
    if (dueTasks.length > 5) lines.push("…")
    // The bar centers tooltip text. Padding every line to the longest (the
    // bar font is monospace) makes the centered block read left-aligned. Qt
    // drops trailing spaces when it centers a line, so each line ends with
    // an invisible word joiner (U+2060) that keeps the padding counted.
    var width = 0
    for (var j = 0; j < lines.length; j++) width = Math.max(width, lines[j].length)
    for (var k = 0; k < lines.length; k++) lines[k] = lines[k] + " ".repeat(width - lines[k].length) + "\u2060"
    return lines.join("\n")
  }
  readonly property bool hasProblem: svc.lastError !== ""

  // ---------------------------------------------------------------- keyboard

  readonly property var cursorTask: cursorActive && flatTasks.length > 0
    ? flatTasks[Math.max(0, Math.min(cursorPos, flatTasks.length - 1))] : null

  function cursorIs(index) { return cursorActive && cursorPos === index }

  function setCursor(index) {
    if (index < 0 || index >= flatTasks.length) return
    cursorActive = true
    cursorPos = index
  }

  function moveCursor(dy) {
    if (flatTasks.length === 0 || dy === 0) return
    if (!cursorActive) { setCursor(0); scrollCursorIntoView(); return }
    cursorPos = Math.max(0, Math.min(flatTasks.length - 1, cursorPos + dy))
    scrollCursorIntoView()
  }

  function scrollCursorIntoView() {
    if (!panelFlick || !content) return
    var index = cursorPos
    Qt.callLater(function() {
      var item = content.rowAt(index)
      if (!item) return
      var margin = Style.space(6)
      var top = item.mapToItem(panelFlick.contentItem, 0, 0).y
      var bottom = top + item.height
      var maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
      if (top < panelFlick.contentY + margin) panelFlick.contentY = Math.max(0, top - margin)
      else if (bottom > panelFlick.contentY + panelFlick.height - margin)
        panelFlick.contentY = Math.min(maxY, bottom + margin - panelFlick.height)
    })
  }

  function setCursorStatus(type) {
    var t = cursorTask
    if (!t) return
    var symbol = type === "NEXT" ? svc.nextSymbol(t.status) : svc.symbolFor(type)
    if (symbol !== "") svc.setStatus(t, symbol)
  }

  // ---------------------------------------------------------------- task menu

  function taskMenuItems(t) {
    var items = []
    if (isOpen(t)) items.push({ label: strings.t("menu.done"), action: "DONE" })
    else items.push({ label: strings.t("menu.reopen"), action: "TODO" })
    if (isOpen(t) && t.statusType !== "IN_PROGRESS" && svc.symbolFor("IN_PROGRESS") !== "")
      items.push({ label: strings.t("menu.inProgress"), action: "IN_PROGRESS" })
    if (isOpen(t) && svc.symbolFor("CANCELLED") !== "")
      items.push({ label: strings.t("menu.cancel"), action: "CANCELLED" })
    items.push({ label: strings.t("openObsidian"), action: "OPEN" })
    return items
  }

  function openTaskMenu(task, item, x, y) {
    if (!task || !content) return
    var p = item.mapToItem(content, x, y)
    menuX = p.x
    menuY = p.y
    menuIndex = 0
    menuTask = task
  }

  function closeTaskMenu() { menuTask = null }

  function moveMenu(dy) {
    var n = menuItems.length
    if (n > 0 && dy !== 0) menuIndex = (menuIndex + (dy > 0 ? 1 : -1) + n) % n
  }

  function triggerMenu(index) {
    var t = menuTask
    var item = menuItems[index]
    closeTaskMenu()
    if (!t || !item) return
    if (item.action === "OPEN") { svc.openInObsidian(t); close(); return }
    var symbol = svc.symbolFor(item.action)
    if (symbol !== "") svc.setStatus(t, symbol)
  }

  function openSettings() {
    menuTask = null
    settingsMode = true
    if (!svc.notesLoaded) svc.listNotes()
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { if (content) content.focusSettings() })
  }

  function closeSettings() {
    settingsMode = false
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { if (content) content.forceActiveFocus() })
  }

  function focusAdd() { if (content) content.focusAdd() }
  function focusFilter() { if (content) content.focusFilter() }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    cursorActive = false
    cursorPos = 0
    svc.notice = ""
    svc.refresh()
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() {
      if (!content) return
      if (settingsMode) content.focusSettings()
      else if (wantAdd) content.focusAdd()
      else content.forceActiveFocus()
      wantAdd = false
    })
  } else {
    wantAdd = false
    menuTask = null
    settingsMode = false
  }
  onFlatTasksChanged: {
    // The list was reread: a menu would point at a task that may have moved.
    menuTask = null
    if (cursorPos >= flatTasks.length) cursorPos = Math.max(0, flatTasks.length - 1)
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function addPrompt(): void {
      if (root.opened) root.focusAdd()
      else { root.wantAdd = true; root.open() }
    }
    function add(text: string): string { return svc.add(text) ? "ok" : "busy" }
    function refresh(): string { svc.refresh(); return "ok" }
    function openSettings(): void { root.openSettings(); root.open() }
    function count(): string { return String(root.counts.overdue + root.counts.today) + "\t" + String(root.counts.open) }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barLabel
    // The bar's own color, like the other widgets: overdue tasks are shown in
    // the popup, not by recoloring the bar (themes often render "urgent" dim).
    tooltipText: root.barTooltip
    onPressed: function(b) {
      if (b === Qt.RightButton) svc.refresh()
      else if (b === Qt.MiddleButton) svc.openInObsidian(null)
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(460))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(640))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias panelFlick: panelFlick
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      blocked: root.settingsMode || addField.activeFocus || filterField.activeFocus

      function rowAt(index) {
        for (var g = 0; g < groupRepeater.count; g++) {
          var group = groupRepeater.itemAt(g)
          if (!group) continue
          var row = group.rowAt(index)
          if (row) return row
        }
        return null
      }

      function focusAdd() { addField.forceActiveFocus() }
      function focusSettings() { settingsPage.forceActiveFocus() }
      function focusFilter() { filterField.visible = true; filterField.forceActiveFocus() }
      function backToList() {
        keyCatcher.forceActiveFocus()
        if (!root.cursorActive && root.flatTasks.length > 0) root.setCursor(0)
      }

      onMoveRequested: function(dx, dy) {
        if (root.menuTask) root.moveMenu(dy)
        else root.moveCursor(dy)
      }
      onActivateRequested: {
        if (root.menuTask) root.triggerMenu(root.menuIndex)
        else root.setCursorStatus("NEXT")
      }
      onDeleteRequested: if (!root.menuTask) root.setCursorStatus("DONE")
      onCloseRequested: {
        if (root.menuTask) root.closeTaskMenu()
        else if (root.filterText !== "") root.filterText = ""
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (root.menuTask) { root.closeTaskMenu(); return }
        if (t === "-") root.setCursorStatus("CANCELLED")
        else if (t === "i" || t === "I") root.setCursorStatus("IN_PROGRESS")
        else if (t === "u" || t === "U") root.setCursorStatus("TODO")
        else if (t === "o" || t === "O") { svc.openInObsidian(root.cursorTask); root.close() }
        else if (t === "a" || t === "A" || t === "n" || t === "N") Qt.callLater(focusAdd)
        else if (t === "/" || t === "f" || t === "F") Qt.callLater(focusFilter)
        else if (t === "r" || t === "R") svc.refresh()
        else if (t === "d" || t === "D") svc.includeDone = !svc.includeDone
        else if (t === "," || t === "s" || t === "S") root.openSettings()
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
          spacing: Style.space(10)

          PanelHero {
            id: hero
            width: parent.width
            visible: !root.settingsMode
            title: svc.vaultName !== "" ? strings.t("title") + " · " + svc.vaultName : strings.t("title")
            meta: root.heroMeta()
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.glyphList
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
              }
            }
            trailingControl: Component {
              Row {
                spacing: Style.space(2)
                PanelActionButton {
                  iconText: root.glyphDone
                  tooltipText: svc.includeDone ? strings.t("hideDone") : strings.t("showDone")
                  foreground: hero.foreground
                  fontFamily: hero.fontFamily
                  hasCursor: svc.includeDone
                  onClicked: svc.includeDone = !svc.includeDone
                }
                PanelActionButton {
                  iconText: root.glyphOpen
                  tooltipText: strings.t("openObsidian")
                  foreground: hero.foreground
                  fontFamily: hero.fontFamily
                  onClicked: { svc.openInObsidian(null); root.close() }
                }
                PanelActionButton {
                  iconText: root.glyphSettings
                  tooltipText: strings.t("settings.open")
                  foreground: hero.foreground
                  fontFamily: hero.fontFamily
                  onClicked: root.openSettings()
                }
                PanelActionButton {
                  iconText: root.glyphRefresh
                  tooltipText: strings.t("refresh")
                  foreground: hero.foreground
                  fontFamily: hero.fontFamily
                  enabled: !svc.busy
                  onClicked: svc.refresh()
                }
              }
            }
          }

          // The list; the settings screen takes its place.
          Column {
            id: listPart
            width: parent.width
            spacing: Style.space(10)
            visible: !root.settingsMode

            // Quick add: Return writes the task to the inbox note; Escape goes back to the list.
            RowLayout {
              width: parent.width
              spacing: Style.space(6)
              Text {
                textFormat: Text.PlainText
                text: root.glyphPlus
                color: addField.activeFocus ? root.foreground : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                Layout.alignment: Qt.AlignVCenter
              }
              TextField {
                id: addField
                Layout.fillWidth: true
                placeholderText: strings.t("add.placeholder")
                foreground: root.foreground
                maximumLength: 500
                enabled: svc.vaultPath !== ""
                Keys.onEscapePressed: { text = ""; keyCatcher.backToList() }
                Keys.onReturnPressed: if (svc.add(text)) text = ""
                Keys.onEnterPressed: if (svc.add(text)) text = ""
                Keys.onDownPressed: keyCatcher.backToList()
              }
            }

            // Filter: words, #tags or a folder name, all of which must match.
            RowLayout {
              width: parent.width
              spacing: Style.space(6)
              visible: filterField.visible
              Text {
                textFormat: Text.PlainText
                text: root.glyphFilter
                color: filterField.activeFocus ? root.foreground : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                Layout.alignment: Qt.AlignVCenter
              }
              TextField {
                id: filterField
                Layout.fillWidth: true
                visible: root.filterText !== "" || activeFocus
                placeholderText: strings.t("filter.placeholder")
                foreground: root.foreground
                maximumLength: 200
                text: root.filterText
                onTextEdited: { root.filterText = text; root.cursorPos = 0 }
                Keys.onEscapePressed: { root.filterText = ""; keyCatcher.backToList() }
                Keys.onReturnPressed: keyCatcher.backToList()
                Keys.onEnterPressed: keyCatcher.backToList()
                Keys.onDownPressed: keyCatcher.backToList()
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: text !== ""
              width: parent.width
              text: root.errorText()
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            Text {
              textFormat: Text.PlainText
              visible: text !== ""
              width: parent.width
              text: root.noticeText()
              color: svc.notice === "stale" || svc.notice === "recurring" ? root.urgent : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.WordWrap
            }

            Repeater {
              id: groupRepeater
              model: root.groups

              TaskGroup {
                required property var modelData
                required property int index
                width: column.width
                group: modelData
                offset: root.groupOffset(index)
              }
            }

            Text {
              textFormat: Text.PlainText
              visible: svc.loaded && svc.lastError === "" && root.flatTasks.length === 0
              width: parent.width
              text: root.filterText !== "" ? strings.t("emptyFilter") : strings.t("empty")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
            }

            Text {
              textFormat: Text.PlainText
              visible: svc.truncated
              width: parent.width
              text: strings.t("truncated").arg(Commons.I18n.formatNumber(svc.tasks.length))
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: strings.t("keys")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          SettingsPage {
            id: settingsPage
            width: parent.width
            visible: root.settingsMode
            // Through root: inside this element, "svc" would name its own property.
            svc: root.service
            strings: root.catalog
            foreground: root.foreground
            dim: root.dim
            urgent: root.urgent
            fontFamily: root.fontFamily
            onBack: root.closeSettings()
          }
        }
      }

      // The task menu sits over the scrolling list, so the panel's edge doesn't
      // clip it. A click anywhere else closes it.
      MouseArea {
        anchors.fill: parent
        visible: root.menuTask !== null
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onPressed: root.closeTaskMenu()
      }

      BorderSurface {
        id: taskMenu
        visible: root.menuTask !== null
        width: Math.max(Style.space(180), menuColumn.implicitWidth) + padding * 2
        height: menuColumn.implicitHeight + padding * 2
        x: Math.max(0, Math.min(root.menuX, parent.width - width))
        y: Math.max(0, Math.min(root.menuY, parent.height - height))
        radius: Style.cornerRadius
        color: Commons.Color.popups.background
        borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
        padding: Style.spacing.sm

        Column {
          id: menuColumn
          x: taskMenu.contentLeftInset
          y: taskMenu.contentTopInset
          width: taskMenu.width - taskMenu.contentLeftInset - taskMenu.contentRightInset

          Repeater {
            model: root.menuItems
            delegate: PopupMenuRow {
              required property var modelData
              required property int index
              text: modelData.label
              // Hover and the keyboard share one lit row.
              highlighted: root.menuIndex === index
              HoverHandler { onHoveredChanged: if (hovered) root.menuIndex = index }
              onTriggered: root.triggerMenu(index)
            }
          }
        }
      }
    }
  }

  component TaskGroup: Column {
    id: groupColumn
    property var group: null
    property int offset: 0
    spacing: Style.space(3)

    function rowAt(index) {
      for (var i = 0; i < rows.count; i++) {
        var row = rows.itemAt(i)
        if (row && row.flat === index) return row
      }
      return null
    }

    PanelSectionHeader {
      text: groupColumn.group ? root.groupTitle(groupColumn.group.id) + "  " + groupColumn.group.tasks.length : ""
      foreground: groupColumn.group && groupColumn.group.id === "overdue" ? root.urgent : root.foreground
      fontFamily: root.fontFamily
    }

    Repeater {
      id: rows
      model: groupColumn.group ? groupColumn.group.tasks : []
      TaskRow {
        required property var modelData
        required property int index
        width: groupColumn.width
        task: modelData
        flat: groupColumn.offset + index
      }
    }
  }

  component TaskRow: CursorSurface {
    id: row
    property var task: null
    property int flat: 0
    readonly property bool finished: task !== null && !root.isOpen(task)

    hasCursor: root.cursorIs(flat)
    current: task !== null && task.statusType === "IN_PROGRESS"
    foreground: root.foreground
    implicitHeight: rowLayout.implicitHeight + Style.spacing.rowPaddingX
    opacity: finished ? 0.55 : 1.0

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor(row.flat)
      // The checkbox changes the status; anywhere else on the task opens its menu.
      onClicked: function(mouse) { root.openTaskMenu(row.task, row, mouse.x, mouse.y) }
    }

    RowLayout {
      id: rowLayout
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)

      Text {
        id: checkbox
        textFormat: Text.PlainText
        text: row.task ? root.statusGlyph(row.task) : ""
        color: row.task && row.task.statusType === "IN_PROGRESS" ? Commons.Color.accent : root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
        Layout.alignment: Qt.AlignTop

        MouseArea {
          // A little larger than the glyph, so it is easy to hit.
          anchors.fill: parent
          anchors.margins: -Style.space(6)
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onEntered: root.setCursor(row.flat)
          onClicked: {
            root.closeTaskMenu()
            svc.setStatus(row.task, svc.nextSymbol(row.task.status))
          }
        }
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: row.task ? (root.priorityMark(row.task.priority) !== "" ? root.priorityMark(row.task.priority) + " " : "") + row.task.description : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.strikeout: row.task !== null && row.task.statusType === "CANCELLED"
          wrapMode: Text.WordWrap
          maximumLineCount: 2
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          text: row.task ? root.subtitle(row.task) : ""
          color: row.task && root.isOpen(row.task) && root.dateOf(row.task) !== "" && root.dateOf(row.task) < svc.today ? root.urgent : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      Text {
        textFormat: Text.PlainText
        visible: row.task !== null && row.task.recurring
        text: root.glyphRepeat
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        Layout.alignment: Qt.AlignVCenter
      }
    }
  }
}
