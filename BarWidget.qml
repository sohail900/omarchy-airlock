import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// The bar side of Airlock: how many agents are waiting on you, and the panel
// where you answer them.
//
// State comes from the queue file the service publishes rather than an IPC
// poll, so every monitor's bar updates the moment the queue changes.
Panel {
  id: root
  moduleName: "io.github.sohail900.airlock"
  ipcTarget: "airlock.panel"

  readonly property string queuePath: Quickshell.env("HOME") + "/.local/state/omarchy/airlock/queue.json"
  readonly property bool hideWhenEmpty: root.setting("hideWhenEmpty", false) === true
  readonly property int urgentAfterSec: Number(root.setting("urgentAfterSec", 60)) || 60

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  property var entries: []
  property var agents: []
  property int selectedIndex: 0
  property double nowMs: Date.now()

  readonly property int pendingCount: root.entries.length
  readonly property bool waiting: root.pendingCount > 0
  readonly property var selected: (root.selectedIndex >= 0 && root.selectedIndex < root.entries.length)
    ? root.entries[root.selectedIndex] : null
  readonly property double oldestAt: {
    var oldest = 0
    for (var i = 0; i < root.entries.length; i++) {
      var at = Number(root.entries[i].receivedAt) || 0
      if (at > 0 && (oldest === 0 || at < oldest)) oldest = at
    }
    return oldest
  }
  readonly property bool alarming: root.waiting && root.oldestAt > 0
    && (root.nowMs - root.oldestAt) / 1000 >= root.urgentAfterSec

  function loadQueue(raw) {
    var parsed
    try {
      parsed = JSON.parse(raw)
    } catch (e) {
      parsed = null
    }
    var list = (parsed && Array.isArray(parsed.entries)) ? parsed.entries : []
    root.entries = list
    root.agents = (parsed && Array.isArray(parsed.agents)) ? parsed.agents : []
    if (root.selectedIndex >= list.length) root.selectedIndex = Math.max(0, list.length - 1)
    // An emptied queue leaves the panel open on its empty state rather than
    // yanking itself shut under whoever was reading it.
  }

  function select(delta) {
    if (root.entries.length === 0) return
    root.selectedIndex = (root.selectedIndex + delta + root.entries.length) % root.entries.length
  }

  function callService(method, arg) {
    var command = ["omarchy-shell", "-q", "airlock", method]
    if (arg !== undefined) command.push(arg)
    Quickshell.execDetached(command)
  }

  function decideSelected(decision) {
    if (!root.selected) return
    Quickshell.execDetached(["omarchy-shell", "-q", "airlock", "decideId", root.selected.id, decision])
  }

  function alwaysAllowSelected() {
    if (!root.selected) return
    root.callService("alwaysAllow", root.selected.id)
  }

  function allowAll() { root.callService("allowAll") }

  // `e` sends you to the pane that is blocked. Herdr and tmux both know how
  // to focus one; without either there is nowhere to send you.
  function jumpToSelected() {
    var entry = root.selected
    if (!entry || !entry.pane) return
    if (entry.paneKind === "tmux") Quickshell.execDetached(["tmux", "switch-client", "-t", entry.pane])
    else if (entry.paneKind === "herdr") Quickshell.execDetached(["herdr", "focus", entry.pane])
    else return
    root.close()
  }

  function elapsedLabel(entry) {
    if (!entry) return ""
    var seconds = Math.max(0, Math.floor((root.nowMs - Number(entry.receivedAt || 0)) / 1000))
    var minutes = Math.floor(seconds / 60)
    var rest = seconds % 60
    return minutes + ":" + (rest < 10 ? "0" + rest : String(rest))
  }

  // The detail split into lines so a diff can be coloured per line instead of
  // rendered as one grey block.
  readonly property int detailLineLimit: 14
  readonly property var detailLines: {
    if (!root.selected || !root.selected.detail) return []
    var lines = String(root.selected.detail).split("\n")
    if (lines.length <= root.detailLineLimit) return lines
    var capped = lines.slice(0, root.detailLineLimit)
    capped.push("… " + (lines.length - root.detailLineLimit) + " more lines")
    return capped
  }

  function isUnsupervised(mode) {
    return mode === "bypassPermissions" || mode === "dontAsk" || mode === "auto"
  }

  // Plain words, not the agent's internal enum. "auto" is the one that has to
  // read instantly, because it is the one that means nobody is being asked.
  function modeLabel(mode) {
    if (root.isUnsupervised(mode)) return "auto"
    if (mode === "acceptEdits") return "accepts edits"
    if (mode === "plan") return "planning"
    return "asks"
  }

  readonly property int unsupervisedCount: {
    var n = 0
    for (var i = 0; i < root.agents.length; i++) {
      if (root.isUnsupervised(root.agents[i].mode)) n += 1
    }
    return n
  }

  function detailLineColor(line) {
    var head = String(line || "").charAt(0)
    if (head === "+") return Color.accent
    if (head === "-") return root.urgent
    return root.dim
  }

  // The icon holds its slot whether or not anything is waiting, the way the
  // other bar widgets do. Auto-hiding is opt-in, and even then it fades.
  opacity: (root.waiting || !root.hideWhenEmpty) ? 1 : 0
  visible: opacity > 0
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Behavior on opacity {
    NumberAnimation { duration: 180; easing.type: Easing.InOutQuad }
  }

  FileView {
    id: queueFile
    path: root.queuePath
    watchChanges: true
    printErrors: false
    onLoaded: root.loadQueue(text())
    onLoadFailed: root.loadQueue("")
    onFileChanged: reload()
  }

  Timer {
    interval: 1000
    running: root.waiting
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // nf-md-shield_lock, in the same Material range the first-party widgets draw from.
    text: "󰦝"
    active: root.alarming
    // Idle is legible but quiet; a waiting queue or a live agent brings the
    // glyph fully up.
    opacity: (root.waiting || root.agents.length > 0) ? 1 : 0.55

    Behavior on opacity {
      NumberAnimation { duration: 180; easing.type: Easing.InOutQuad }
    }
    tooltipText: {
      if (root.waiting) {
        return root.pendingCount === 1 ? "1 agent waiting for you"
                                       : root.pendingCount + " agents waiting for you"
      }
      if (root.agents.length === 0) return "Airlock · no agents running"
      if (root.unsupervisedCount > 0) {
        return root.unsupervisedCount === 1 ? "1 agent running in auto mode"
                                            : root.unsupervisedCount + " agents running in auto mode"
      }
      return root.agents.length === 1 ? "1 agent running · nothing waiting"
                                      : root.agents.length + " agents running · nothing waiting"
    }
    onPressed: root.toggle()

    Rectangle {
      opacity: root.waiting ? 1 : 0
      visible: opacity > 0
      scale: root.waiting ? 1 : 0.6
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.topMargin: Style.spacing.xxs
      width: badge.implicitWidth + Style.spacing.xs * 2
      height: badge.implicitHeight + Style.spacing.xxs
      radius: height / 2
      color: root.alarming ? root.urgent : Color.accent

      Behavior on opacity {
        NumberAnimation { duration: 180; easing.type: Easing.InOutQuad }
      }
      Behavior on scale {
        NumberAnimation { duration: 220; easing.type: Easing.OutBack }
      }
      Behavior on color {
        ColorAnimation { duration: 250 }
      }

      Text {
        id: badge
        anchors.centerIn: parent
        text: String(root.pendingCount)
        color: Color.popups.background
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(520))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(520))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent

      onMoveRequested: function(dx, dy) { if (dy !== 0) root.select(dy > 0 ? 1 : -1) }
      // Enter and Space deliberately do nothing. The panel takes keyboard
      // focus the moment a request lands, so a stray Return meant for the
      // editor you were typing in would otherwise approve whatever an agent
      // just asked for. Approving is always a deliberate `y`.
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        var key = String(t || "")
        if (key === "y") root.decideSelected("allow")
        else if (key === "n") root.decideSelected("deny")
        else if (key === "a") root.alwaysAllowSelected()
        else if (key === "A") root.allowAll()
        else if (key === "e") root.jumpToSelected()
        else if (key === "j") root.select(1)
        else if (key === "k") root.select(-1)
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
            width: parent.width
            visible: !!root.selected
            title: root.selected ? root.selected.subject : ""
            meta: {
              if (!root.selected) return ""
              var parts = [root.selected.agent, root.selected.repo, root.selected.tool, root.elapsedLabel(root.selected)]
              if (root.selected.pane) parts.push(root.selected.paneKind + " " + root.selected.pane)
              return parts.join("  ·  ")
            }
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          // ----------------------------------------------- what it wants to do
          Column {
            width: parent.width
            spacing: 0
            visible: root.detailLines.length > 0

            Repeater {
              model: root.detailLines

              delegate: Text {
                required property string modelData
                width: column.width
                text: modelData
                color: root.detailLineColor(modelData)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }
            }
          }

          PanelSeparator { width: parent.width; visible: root.pendingCount > 1 }

          // ------------------------------------------------- the rest of the queue
          Column {
            width: parent.width
            spacing: Style.spacing.xxs
            visible: root.pendingCount > 1

            Repeater {
              model: root.entries

              delegate: Rectangle {
                required property int index
                required property var modelData
                width: column.width
                height: Style.spacing.popupRowHeight
                radius: Style.cornerRadius
                color: index === root.selectedIndex ? Style.selectedFillFor(root.foreground, Color.accent) : "transparent"

                Text {
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.leftMargin: Style.spacing.sm
                  anchors.rightMargin: Style.spacing.sm
                  anchors.verticalCenter: parent.verticalCenter
                  text: modelData.agent + " · " + modelData.repo + " · " + modelData.tool + " · " + modelData.subject
                  color: index === root.selectedIndex ? root.foreground : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }

                MouseArea {
                  anchors.fill: parent
                  onClicked: root.selectedIndex = parent.index
                }
              }
            }
          }

          PanelSeparator { width: parent.width; visible: !!root.selected }

          // ------------------------------------------------------------ actions
          Row {
            width: parent.width
            spacing: Style.spacing.controlGap
            visible: !!root.selected

            Button {
              text: "Allow"
              bordered: true
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.decideSelected("allow")
            }

            Button {
              text: "Deny"
              bordered: true
              foreground: root.urgent
              fontFamily: root.fontFamily
              onClicked: root.decideSelected("deny")
            }

            Button {
              text: "Always allow"
              bordered: true
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.alwaysAllowSelected()
            }

            Button {
              visible: !!root.selected && !!root.selected.pane
              text: "Jump to pane"
              bordered: true
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.jumpToSelected()
            }
          }

          Text {
            width: parent.width
            visible: !!root.selected
            text: "y allow   n deny   a always allow   e jump   ⇧A allow all   ↑↓ move   esc later"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }

          // ------------------------------------------------- who is running
          //
          // The queue only ever shows agents that stopped to ask. This shows
          // the ones that did not -- which is the more useful half when you
          // are running several and one of them is on auto.
          PanelSeparator { width: parent.width; visible: root.agents.length > 0 && root.pendingCount > 0 }

          PanelSectionHeader {
            width: parent.width
            visible: root.agents.length > 0
            text: "Running"
            foreground: root.dim
            fontFamily: root.fontFamily
          }

          Column {
            width: parent.width
            spacing: Style.spacing.xxs
            visible: root.agents.length > 0

            Repeater {
              model: root.agents

              delegate: Item {
                required property var modelData
                width: column.width
                height: Style.spacing.popupRowHeight

                Text {
                  id: agentLabel
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - modeChip.width - Style.spacing.controlGap
                  text: modelData.agent + " · " + modelData.repo
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }

                Rectangle {
                  id: modeChip
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  width: modeText.implicitWidth + Style.spacing.sm * 2
                  height: modeText.implicitHeight + Style.spacing.xxs
                  radius: height / 2
                  color: root.isUnsupervised(modelData.mode)
                    ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.18)
                    : "transparent"
                  border.width: root.isUnsupervised(modelData.mode) ? 0 : 1
                  border.color: Qt.rgba(root.dim.r, root.dim.g, root.dim.b, 0.5)

                  Text {
                    id: modeText
                    anchors.centerIn: parent
                    text: root.modeLabel(modelData.mode)
                    color: root.isUnsupervised(modelData.mode) ? root.urgent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }
                }
              }
            }
          }

          Item {
            width: parent.width
            height: Style.space(56)
            visible: root.pendingCount === 0 && root.agents.length === 0

            Column {
              anchors.centerIn: parent
              width: parent.width
              spacing: Style.spacing.xs

              Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: "No agents running"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              Text {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: "Airlock steps in when one asks for permission."
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }
        }
      }
    }
  }
}
