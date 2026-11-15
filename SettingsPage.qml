import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The widget's settings, inside its popup: which notes the list reads, and
// the note new tasks go to. Each change is written to shell.json at once
// (Service.saveSetting, through `omarchy-bar set`).
FocusScope {
  id: page

  required property var svc
  required property var strings
  property color foreground: Commons.Color.foreground
  property color dim: Qt.darker(foreground, 1.55)
  property color urgent: Commons.Color.urgent
  property string fontFamily: Style.font.family

  signal back()

  readonly property string glyphFolder: String.fromCodePoint(0xF024B)  // folder-outline
  readonly property string glyphNote: String.fromCodePoint(0xF0219)    // file-document-outline
  readonly property string glyphRemove: String.fromCodePoint(0xF0156) // close
  readonly property string glyphBack: String.fromCodePoint(0xF004D)   // arrow-left

  // The "paths" setting as a list ("A.md, Projets/" -> ["A.md", "Projets/"]).
  readonly property var pathList: {
    var parts = String(svc.paths || "").split(/[,;\n]/)
    var out = []
    for (var i = 0; i < parts.length; i++) {
      var p = parts[i].trim()
      if (p !== "" && out.indexOf(p) === -1) out.push(p)
    }
    return out
  }

  readonly property var countByPath: {
    var map = {}
    for (var i = 0; i < svc.notes.length; i++) map[svc.notes[i].path] = svc.notes[i].tasks
    for (var j = 0; j < svc.folders.length; j++) map[svc.folders[j].path + "/"] = svc.folders[j].tasks
    return map
  }

  // Folders, then notes; those holding open tasks first, so the useful ones
  // come up before the 1,500 others. Already chosen paths are left out.
  readonly property var pathOptions: {
    var withTasks = []
    var without = []
    function push(path, count, isFolder) {
      if (page.pathList.indexOf(path) !== -1) return
      var o = {
        value: path,
        label: (isFolder ? page.glyphFolder : page.glyphNote) + "  " + path,
        description: page.countText(count)
      }
      if (count > 0) withTasks.push(o)
      else without.push(o)
    }
    for (var i = 0; i < svc.folders.length; i++) push(svc.folders[i].path + "/", svc.folders[i].tasks, true)
    for (var j = 0; j < svc.notes.length; j++) push(svc.notes[j].path, svc.notes[j].tasks, false)
    return withTasks.concat(without)
  }

  readonly property var inboxOptions: {
    var out = []
    var current = svc.inboxNote
    var found = false
    for (var i = 0; i < svc.notes.length; i++) {
      var n = svc.notes[i]
      if (n.path === current) found = true
      out.push({ value: n.path, label: n.path, description: page.countText(n.tasks) })
    }
    // The current note may not exist yet: it is created on the first add.
    if (!found && current !== "") out.unshift({ value: current, label: current, description: strings.t("settings.created") })
    return out
  }

  function countText(n) {
    return n > 0 ? strings.tn("settings.tasks", n).arg(Commons.I18n.formatNumber(n)) : strings.t("settings.noTask")
  }

  function savePaths(list) { svc.saveSetting("paths", list.join(", ")) }
  function addPath(path) {
    if (path === "" || pathList.indexOf(path) !== -1) return
    savePaths(pathList.concat([path]))
  }
  function removePath(path) { savePaths(pathList.filter(function(p) { return p !== path })) }

  function saveVault(text) {
    var t = String(text || "").trim()
    if (t !== svc.vaultSetting) svc.saveSetting("vaultPath", t)
  }

  implicitHeight: column.implicitHeight
  Keys.onEscapePressed: page.back()


  Column {
    id: column
    width: page.width
    spacing: Style.space(12)

    RowLayout {
      width: parent.width
      spacing: Style.space(6)
      PanelActionButton {
        iconText: page.glyphBack
        tooltipText: strings.t("settings.back")
        foreground: page.foreground
        fontFamily: page.fontFamily
        onClicked: page.back()
      }
      Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        text: strings.t("settings.title")
        color: page.foreground
        font.family: page.fontFamily
        font.pixelSize: Style.font.heading
        font.bold: true
      }
    }

    // -------------------------------------------------- notes read

    PanelSectionHeader {
      text: strings.t("settings.paths")
      foreground: page.foreground
      fontFamily: page.fontFamily
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      text: page.pathList.length === 0 ? strings.t("settings.pathsAll") : strings.t("settings.pathsHint")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }

    Column {
      width: parent.width
      spacing: Style.space(2)
      visible: page.pathList.length > 0

      Repeater {
        model: page.pathList
        delegate: RowLayout {
          required property string modelData
          width: parent.width
          spacing: Style.space(8)
          Text {
            textFormat: Text.PlainText
            text: modelData.slice(-1) === "/" ? page.glyphFolder : page.glyphNote
            color: page.dim
            font.family: page.fontFamily
            font.pixelSize: Style.font.body
          }
          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: modelData
            color: page.foreground
            font.family: page.fontFamily
            font.pixelSize: Style.font.body
            elide: Text.ElideMiddle
          }
          Text {
            textFormat: Text.PlainText
            readonly property var count: page.countByPath[modelData]
            visible: svc.notesLoaded
            text: count === undefined ? strings.t("settings.missing") : page.countText(count)
            color: count === undefined ? page.urgent : page.dim
            font.family: page.fontFamily
            font.pixelSize: Style.font.caption
          }
          PanelActionButton {
            iconText: page.glyphRemove
            tooltipText: strings.t("settings.remove")
            foreground: page.foreground
            hoverColor: page.urgent
            fontFamily: page.fontFamily
            onClicked: page.removePath(modelData)
          }
        }
      }
    }

    SearchableDropdown {
      id: pathPicker
      width: parent.width
      showLabel: false
      enabled: svc.vaultPath !== ""
      triggerLabel: svc.notesLoaded ? "" : strings.t("settings.loading")
      placeholderText: strings.t("settings.addPath")
      emptyText: strings.t("settings.noMatch")
      foreground: page.foreground
      fontFamily: page.fontFamily
      options: page.pathOptions
      value: ""
      onChanged: function(v) { page.addPath(v); pathPicker.value = "" }
    }

    Toggle {
      width: parent.width
      label: svc.globalFilter !== ""
        ? strings.t("settings.globalFilter").arg(svc.globalFilter)
        : strings.t("settings.globalFilterNone")
      description: strings.t("settings.globalFilterHint")
      checked: svc.useGlobalFilter
      foreground: page.foreground
      fontFamily: page.fontFamily
      onClicked: svc.saveSetting("useGlobalFilter", !svc.useGlobalFilter)
    }

    // -------------------------------------------------- inbox

    PanelSectionHeader {
      text: strings.t("settings.inbox")
      foreground: page.foreground
      fontFamily: page.fontFamily
    }

    SearchableDropdown {
      width: parent.width
      showLabel: false
      enabled: svc.vaultPath !== ""
      placeholderText: strings.t("settings.searchNote")
      emptyText: strings.t("settings.noMatch")
      foreground: page.foreground
      fontFamily: page.fontFamily
      options: page.inboxOptions
      value: svc.inboxNote
      onChanged: function(v) { if (v !== "" && v !== svc.inboxNote) svc.saveSetting("inboxNote", v) }
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      text: strings.t("settings.inboxHint")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }

    // -------------------------------------------------- display

    PanelSectionHeader {
      text: strings.t("settings.display")
      foreground: page.foreground
      fontFamily: page.fontFamily
    }

    Text {
      textFormat: Text.PlainText
      text: strings.t("settings.barShows")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
    ButtonGroup {
      focusable: true
      foreground: page.foreground
      fontFamily: page.fontFamily
      options: [
        { value: "Task", label: strings.t("settings.barTask") },
        { value: "Due", label: strings.t("settings.barDue") },
        { value: "Open", label: strings.t("settings.barOpen") },
        { value: "Icon", label: strings.t("settings.barIcon") }
      ]
      value: String(svc.setting("barShows", "Task"))
      onChanged: function(v) { svc.saveSetting("barShows", v) }
    }

    Text {
      textFormat: Text.PlainText
      visible: String(svc.setting("barShows", "Task")) === "Task"
      text: strings.t("settings.barLength")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
    ButtonGroup {
      visible: String(svc.setting("barShows", "Task")) === "Task"
      focusable: true
      foreground: page.foreground
      fontFamily: page.fontFamily
      options: [20, 30, 45, 60].map(function(n) {
        return { value: String(n), label: strings.t("settings.chars").arg(Commons.I18n.formatNumber(n)) }
      })
      value: String(svc.intSetting("barTextLength", 30, 10, 120))
      onChanged: function(v) { svc.saveSetting("barTextLength", parseInt(v, 10)) }
    }

    Text {
      textFormat: Text.PlainText
      text: strings.t("settings.refresh")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
    }
    ButtonGroup {
      focusable: true
      foreground: page.foreground
      fontFamily: page.fontFamily
      options: [
        { value: "1", label: "1 min" },
        { value: "5", label: "5 min" },
        { value: "15", label: "15 min" },
        { value: "30", label: "30 min" }
      ]
      value: String(svc.refreshMinutes)
      onChanged: function(v) { svc.saveSetting("refreshMinutes", parseInt(v, 10)) }
    }

    // -------------------------------------------------- vault

    PanelSectionHeader {
      text: strings.t("settings.vault")
      foreground: page.foreground
      fontFamily: page.fontFamily
    }

    TextField {
      id: vaultField
      width: parent.width
      foreground: page.foreground
      maximumLength: 1000
      text: svc.vaultSetting
      placeholderText: svc.lastOpenVault !== "" ? svc.lastOpenVault : strings.t("settings.vaultNone")
      Keys.onReturnPressed: { page.saveVault(text); page.forceActiveFocus() }
      Keys.onEnterPressed: { page.saveVault(text); page.forceActiveFocus() }
      Keys.onEscapePressed: { text = svc.vaultSetting; page.forceActiveFocus() }
      onActiveFocusChanged: if (!activeFocus) page.saveVault(text)
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      text: strings.t("settings.vaultHint")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      visible: svc.saveError !== ""
      text: strings.t("settings.saveFailed").arg(svc.saveError)
      color: page.urgent
      font.family: page.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.WordWrap
    }

    Text {
      textFormat: Text.PlainText
      width: parent.width
      text: strings.t("settings.savedIn")
      color: page.dim
      font.family: page.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }
  }
}
