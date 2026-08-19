// Rule matching for Airlock.
//
// Deliberately dependency-free and side-effect-free so the same file is
// evaluated by the QML service and by `test/rules.test.js` under node.
//
// Evaluation order is deny-first, not first-match-wins: a request that any
// deny rule matches is denied even when an earlier allow rule also matches.
// A permission tool that can be widened by accident is worse than no
// permission tool, so widening never silently beats narrowing.

.pragma library

function normalizePath(path) {
  var value = String(path || "")
  if (value.length > 1 && value.charAt(value.length - 1) === "/") return value.slice(0, -1)
  return value
}

// A rule's `cwd` matches the request when it is absent, "*", the same
// directory, or a parent of it. Prefix comparison is done on path segments so
// /home/me/api does not match a rule scoped to /home/me/ap.
function cwdMatches(ruleCwd, requestCwd) {
  if (!ruleCwd || ruleCwd === "*") return true
  var rule = normalizePath(ruleCwd)
  var request = normalizePath(requestCwd)
  if (rule === request) return true
  return request.indexOf(rule + "/") === 0
}

function fieldMatches(ruleValue, requestValue) {
  if (!ruleValue || ruleValue === "*") return true
  return String(ruleValue) === String(requestValue || "")
}

// `match` is a regular expression tested against the request subject. An
// invalid expression matches nothing rather than throwing, so one bad
// hand-edited rule cannot take the whole queue down.
function subjectMatches(rule, subject) {
  if (!rule.match || rule.match === "*") return true
  try {
    return new RegExp(rule.match).test(String(subject || ""))
  } catch (e) {
    return false
  }
}

function ruleApplies(rule, request) {
  if (!rule || typeof rule !== "object") return false
  if (!fieldMatches(rule.agent, request.agent)) return false
  if (!fieldMatches(rule.tool, request.tool)) return false
  if (!cwdMatches(rule.cwd, request.cwd)) return false
  return subjectMatches(rule, request.subject)
}

function rulesOf(config) {
  if (!config || typeof config !== "object") return []
  return Array.isArray(config.rules) ? config.rules : []
}

// Returns { decision: "allow"|"deny"|"ask", rule: <matched rule or null> }.
// "ask" means no rule applied and a human has to look at it.
function evaluate(config, request) {
  var rules = rulesOf(config)
  var i, rule

  for (i = 0; i < rules.length; i++) {
    rule = rules[i]
    if (rule && rule.action === "deny" && ruleApplies(rule, request)) {
      return { decision: "deny", rule: rule }
    }
  }

  for (i = 0; i < rules.length; i++) {
    rule = rules[i]
    if (rule && rule.action === "allow" && ruleApplies(rule, request)) {
      return { decision: "allow", rule: rule }
    }
  }

  return { decision: "ask", rule: null }
}

function escapeRegExp(value) {
  return String(value).replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
}

// The rule written by the `a` key in the overlay. It is deliberately the
// narrowest useful rule: this exact subject, this agent, this tool, this
// directory tree. Anything broader is a hand edit the user makes knowingly.
function alwaysAllowRule(request) {
  return {
    action: "allow",
    agent: request.agent || "*",
    tool: request.tool || "*",
    cwd: request.cwd || "*",
    match: "^" + escapeRegExp(String(request.subject || "")) + "$",
    note: "added from the Airlock overlay"
  }
}

function defaultConfig() {
  return {
    version: 1,
    rules: [
      { action: "deny", tool: "Bash", match: "\\brm\\s+(-[a-zA-Z]*\\s+)*-[a-zA-Z]*[rf][a-zA-Z]*\\s+/(\\s|$)", note: "rm -rf /" },
      { action: "deny", tool: "Bash", match: "\\b(mkfs|shred)\\b", note: "destroys a filesystem" },
      { action: "deny", tool: "Bash", match: "(>|\\bof=)\\s*/dev/[sn]d[a-z]", note: "writes straight to a block device" },
      { action: "allow", tool: "Bash", match: "^git (status|diff|log|show|branch)\\b", note: "read-only git" },
      { action: "allow", tool: "Bash", match: "^(ls|cat|head|tail|wc|pwd|which|file|stat)\\b", note: "read-only inspection" }
    ]
  }
}
