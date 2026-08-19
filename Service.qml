import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "Rules.js" as Rules

// Airlock: a permission agent for coding agents.
//
// An agent's hook hands a request over IPC and then blocks on a done-file,
// the same handshake the first-party image picker uses. This service owns the
// queue, the rules, and the answers. The bar panel owns everything you see.
//
// The IPC call returns immediately -- omarchy-shell gives callers a 2s
// timeout, nowhere near long enough for a human to read a diff.
Item {
  id: root

  property var shell: null
  property string omarchyPath: ""

  readonly property string home: Quickshell.env("HOME")
  readonly property string stateDir: root.home + "/.local/state/omarchy/airlock"
  readonly property string configDir: root.home + "/.config/omarchy/airlock"
  readonly property string rulesPath: root.configDir + "/rules.json"
  readonly property string queuePath: root.stateDir + "/queue.json"
  readonly property string logPath: root.stateDir + "/decisions.log"

  // The plugin's own directory, so the helper script is found whether this is
  // a git checkout, a clone, or a symlink.
  readonly property string pluginDir: {
    var url = Qt.resolvedUrl(".").toString()
    if (url.indexOf("file://") === 0) url = url.substring(7)
    if (url.length > 1 && url.charAt(url.length - 1) === "/") url = url.slice(0, -1)
    return decodeURIComponent(url)
  }
  readonly property string respondScript: root.pluginDir + "/bin/airlock-respond"

  property var queue: []
  // Live agent sessions keyed by "<agent>:<session>". Every hook event
  // refreshes one, including the ones running unsupervised that never ask for
  // anything -- those are precisely the ones worth being able to see.
  property var sessions: ({})
  property var config: Rules.defaultConfig()

  readonly property int pendingCount: root.queue.length
  readonly property bool autoOpen: root.config && root.config.autoOpen !== false
  readonly property int maxAgeSec: (root.config && Number(root.config.maxAgeSec) > 0) ? Number(root.config.maxAgeSec) : 1800
  readonly property int sessionTtlSec: (root.config && Number(root.config.sessionTtlSec) > 0) ? Number(root.config.sessionTtlSec) : 900

  // ------------------------------------------------------------- queue

  function indexOfId(id) {
    for (var i = 0; i < root.queue.length; i++) {
      if (root.queue[i].id === id) return i
    }
    return -1
  }

  function enqueue(entry) {
    var next = root.queue.slice()
    next.push(entry)
    root.queue = next
    root.publishQueue()
    if (root.autoOpen) root.openPanel()
  }

  function removeAt(index) {
    if (index < 0 || index >= root.queue.length) return
    var next = root.queue.slice()
    next.splice(index, 1)
    root.queue = next
    root.publishQueue()
  }

  // Withdraw a request whose agent has gone away. Nothing is written back:
  // whatever was waiting on this card has already stopped waiting.
  function cancel(id) {
    var index = root.indexOfId(id)
    if (index < 0) return false
    root.removeAt(index)
    return true
  }

  // A hook killed with SIGKILL never runs its trap, so nothing withdraws its
  // card. Age is the only signal left, and a request nobody is blocked on is
  // worse than no request at all.
  function sweepStale() {
    if (root.queue.length === 0) return
    var cutoff = Date.now() - root.maxAgeSec * 1000
    var kept = []
    for (var i = 0; i < root.queue.length; i++) {
      if (root.queue[i].receivedAt >= cutoff) kept.push(root.queue[i])
    }
    if (kept.length === root.queue.length) return
    root.queue = kept
    root.publishQueue()
  }

  // A session announces itself on every hook event, whatever its permission
  // mode. Recording the mode is the point: an agent in auto mode never asks
  // for anything, so the queue alone would leave it invisible.
  function noteSession(payload) {
    var session = String(payload.session || "")
    var agent = String(payload.agent || "agent")
    if (session.length === 0) return
    var key = agent + ":" + session
    var cwd = String(payload.cwd || "")
    var next = {}
    for (var k in root.sessions) next[k] = root.sessions[k]
    next[key] = {
      key: key,
      agent: agent,
      session: session,
      cwd: cwd,
      repo: root.shortRepo(cwd),
      mode: String(payload.mode || "default"),
      pane: String(payload.pane || ""),
      paneKind: String(payload.paneKind || ""),
      lastSeen: Date.now()
    }
    root.sessions = next
  }

  function sessionList() {
    var list = []
    for (var key in root.sessions) list.push(root.sessions[key])
    // Unsupervised first: if something is running without a gate, that is the
    // line you want your eye to land on.
    list.sort(function(a, b) {
      var au = root.isUnsupervised(a.mode) ? 0 : 1
      var bu = root.isUnsupervised(b.mode) ? 0 : 1
      if (au !== bu) return au - bu
      return b.lastSeen - a.lastSeen
    })
    return list
  }

  function isUnsupervised(mode) {
    return mode === "bypassPermissions" || mode === "dontAsk" || mode === "auto"
  }

  // Plain words, not the agent's internal enum. "auto" has to read instantly:
  // it is the one that means nobody is being asked.
  function modeLabel(mode) {
    if (root.isUnsupervised(mode)) return "auto"
    if (mode === "acceptEdits") return "accepts edits"
    if (mode === "plan") return "planning"
    return "asks"
  }

  // A session that has gone quiet for the whole TTL has almost certainly
  // ended; agents do not announce their own exit.
  function sweepSessions() {
    var cutoff = Date.now() - root.sessionTtlSec * 1000
    var next = {}
    var changed = false
    for (var key in root.sessions) {
      if (root.sessions[key].lastSeen >= cutoff) next[key] = root.sessions[key]
      else changed = true
    }
    if (!changed) return
    root.sessions = next
    root.publishQueue()
  }

  // The panel renders from this file rather than polling IPC, so every
  // monitor's bar updates the moment the queue does and a widget reload picks
  // the state straight back up.
  function publishQueue() {
    var summary = { count: root.queue.length, updatedAt: Date.now(), entries: [], agents: root.sessionList() }
    for (var i = 0; i < root.queue.length; i++) {
      var entry = root.queue[i]
      summary.entries.push({
        id: entry.id,
        agent: entry.agent,
        tool: entry.tool,
        repo: entry.repo,
        cwd: entry.cwd,
        subject: entry.subject,
        detail: entry.detail,
        pane: entry.pane,
        paneKind: entry.paneKind,
        receivedAt: entry.receivedAt
      })
    }
    queueFile.setText(JSON.stringify(summary, null, 2))
  }

  function openPanel() {
    Quickshell.execDetached(["omarchy-shell", "-q", "airlock.panel", "open"])
  }

  // ------------------------------------------------------------- requests

  function shortRepo(cwd) {
    var parts = String(cwd || "").split("/")
    for (var i = parts.length - 1; i >= 0; i--) {
      if (parts[i].length > 0) return parts[i]
    }
    return "~"
  }

  // The single string a rule is tested against, and the headline the panel
  // shows. Bash is its command; edits are their path.
  function subjectOf(tool, input) {
    if (!input) return ""
    if (tool === "Bash") return String(input.command || "")
    if (input.file_path) return String(input.file_path)
    if (input.path) return String(input.path)
    if (input.url) return String(input.url)
    return ""
  }

  function detailOf(tool, input) {
    if (!input) return ""
    if (tool === "Bash") return String(input.description || "")
    if (tool === "Edit") return root.diffPreview(String(input.old_string || ""), String(input.new_string || ""))
    if (tool === "Write") return String(input.content || "")
    try {
      return JSON.stringify(input, null, 2)
    } catch (e) {
      return ""
    }
  }

  // A plain -/+ block. Not a real diff algorithm: showing exactly what the
  // agent asked to swap is more honest than a reconstructed hunk.
  function diffPreview(from, to) {
    var lines = []
    var i
    var fromLines = from.length > 0 ? from.split("\n") : []
    var toLines = to.length > 0 ? to.split("\n") : []
    for (i = 0; i < fromLines.length && i < 40; i++) lines.push("- " + fromLines[i])
    if (fromLines.length > 40) lines.push("- … " + (fromLines.length - 40) + " more")
    for (i = 0; i < toLines.length && i < 40; i++) lines.push("+ " + toLines[i])
    if (toLines.length > 40) lines.push("+ … " + (toLines.length - 40) + " more")
    return lines.join("\n")
  }

  function buildEntry(payload, responseFile, doneFile) {
    var tool = String(payload.tool || "")
    var input = payload.input || {}
    var cwd = String(payload.cwd || "")
    return {
      id: String(payload.id || (Date.now() + "-" + Math.floor(Math.random() * 100000))),
      agent: String(payload.agent || "agent"),
      tool: tool,
      input: input,
      cwd: cwd,
      repo: root.shortRepo(cwd),
      subject: root.subjectOf(tool, input),
      detail: root.detailOf(tool, input),
      session: String(payload.session || ""),
      pane: String(payload.pane || ""),
      paneKind: String(payload.paneKind || ""),
      responseFile: responseFile,
      doneFile: doneFile,
      receivedAt: Date.now()
    }
  }

  // ------------------------------------------------------------- answering

  function respond(entry, decision, reason) {
    if (!entry) return
    Quickshell.execDetached([
      root.respondScript,
      entry.responseFile,
      entry.doneFile,
      decision,
      reason || "",
      root.logPath,
      entry.agent,
      entry.tool,
      entry.subject
    ])
  }

  function decideAt(index, decision, reason) {
    if (index < 0 || index >= root.queue.length) return false
    root.respond(root.queue[index], decision, reason)
    root.removeAt(index)
    return true
  }

  function decideId(id, decision, reason) {
    return root.decideAt(root.indexOfId(id), decision, reason)
  }

  function allowAll() {
    var pending = root.queue.slice()
    for (var i = 0; i < pending.length; i++) root.respond(pending[i], "allow", "approved with the rest of the queue")
    root.queue = []
    root.publishQueue()
  }

  function alwaysAllowId(id) {
    var index = root.indexOfId(id)
    if (index < 0) return false
    root.addRule(Rules.alwaysAllowRule(root.queue[index]))
    return root.decideAt(index, "allow", "allowed by a rule you just added")
  }

  function addRule(rule) {
    var next = {}
    var key
    for (key in root.config) next[key] = root.config[key]
    next.rules = Rules.rulesOf(root.config).slice()
    next.rules.push(rule)
    root.config = next
    rulesFile.setText(JSON.stringify(next, null, 2))
  }

  // ------------------------------------------------------------- wiring

  Component.onCompleted: initProc.running = true

  Process {
    id: initProc
    command: ["mkdir", "-p", root.stateDir, root.configDir]
    onExited: {
      rulesFile.reload()
      root.publishQueue()
    }
  }

  Timer {
    interval: 30000
    running: true
    repeat: true
    onTriggered: {
      root.sweepStale()
      root.sweepSessions()
    }
  }

  FileView {
    id: rulesFile
    path: root.rulesPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try {
        var parsed = JSON.parse(text())
        if (parsed && typeof parsed === "object") root.config = parsed
      } catch (e) {
        // A rules file caught mid-edit should not disarm the queue; keep the
        // last good config and let the next save land.
      }
    }
    // No rules file yet: write the shipped defaults so there is something to
    // read and edit rather than an invisible built-in.
    onLoadFailed: rulesFile.setText(JSON.stringify(Rules.defaultConfig(), null, 2))
  }

  FileView {
    id: queueFile
    path: root.queuePath
    atomicWrites: true
    printErrors: false
  }

  IpcHandler {
    target: "airlock"

    // Called by bin/airlock-hook. Returns the decision when a rule settles it
    // outright, or "queued" when a human has to look.
    function request(payloadJson: string, responseFile: string, doneFile: string): string {
      var payload
      try {
        payload = JSON.parse(payloadJson)
      } catch (e) {
        return "error: payload is not json"
      }
      if (!responseFile || !doneFile) return "error: missing response paths"

      root.noteSession(payload)

      var entry = root.buildEntry(payload, responseFile, doneFile)
      var verdict = Rules.evaluate(root.config, entry)

      if (verdict.decision === "allow" || verdict.decision === "deny") {
        var note = verdict.rule && verdict.rule.note ? verdict.rule.note : "matched an Airlock rule"
        root.respond(entry, verdict.decision, note)
        return verdict.decision
      }

      root.enqueue(entry)
      return "queued"
    }

    // Announce a session without asking for anything. Agents in auto mode call
    // this and nothing else, which is how they stay visible in the panel.
    function seen(payloadJson: string): string {
      var payload
      try {
        payload = JSON.parse(payloadJson)
      } catch (e) {
        return "error: payload is not json"
      }
      root.noteSession(payload)
      root.publishQueue()
      return "ok"
    }

    function agents(): string {
      var list = root.sessionList()
      if (list.length === 0) return "no agents seen recently"
      var lines = []
      for (var i = 0; i < list.length; i++) {
        var s = list[i]
        lines.push(s.agent + " · " + s.repo + " · " + root.modeLabel(s.mode))
      }
      return lines.join("\n")
    }

    function cancel(id: string): string {
      return root.cancel(id) ? "cancelled" : "unknown"
    }

    // Answer one specific request. The panel uses this so its own selection,
    // not the service's idea of a cursor, decides what gets answered.
    function decideId(id: string, decision: string): string {
      if (decision !== "allow" && decision !== "deny") return "error: decision must be allow or deny"
      return root.decideId(id, decision, "decided in Airlock") ? decision : "unknown"
    }

    function alwaysAllow(id: string): string {
      return root.alwaysAllowId(id) ? "allow" : "unknown"
    }

    function allowAll(): string {
      var n = root.queue.length
      root.allowAll()
      return String(n)
    }

    // Answer the oldest waiting request. What `airlock allow` on the command
    // line uses, and what makes the decision path scriptable over ssh.
    function decide(decision: string): string {
      if (root.queue.length === 0) return "nothing waiting"
      if (decision !== "allow" && decision !== "deny") return "error: decision must be allow or deny"
      root.decideAt(0, decision, "decided over ipc")
      return decision
    }

    function open(): void { root.openPanel() }
    function count(): string { return String(root.pendingCount) }

    function status(): string {
      var lines = []
      for (var i = 0; i < root.queue.length; i++) {
        var entry = root.queue[i]
        lines.push((i + 1) + ". " + entry.agent + " · " + entry.repo + " · " + entry.tool + " · " + entry.subject)
      }
      return lines.length > 0 ? lines.join("\n") : "nothing waiting"
    }
  }
}
