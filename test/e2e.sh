#!/usr/bin/env bash
# End-to-end test against a running omarchy-shell.
#
# Drives bin/airlock-hook with real Claude Code PreToolUse payloads and
# checks what comes back out, so the whole path is exercised: hook -> IPC ->
# rules or queue -> decision -> hook stdout.
#
# Requires the plugin to be installed and enabled, and the shell running.

set -uo pipefail
HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/bin/airlock-hook"
FAILED=0
PASSED=0

payload() {
  jq -n --arg tool "$1" --arg cmd "$2" --arg cwd "${3:-/home/me/api}" \
    '{ session_id: "test-session", cwd: $cwd, permission_mode: "default",
       hook_event_name: "PreToolUse", tool_name: $tool,
       tool_input: (if $tool == "Bash" then { command: $cmd, description: "test" }
                    else { file_path: $cmd, content: "x" } end) }'
}

decision_of() { printf '%s' "$1" | jq -r '.hookSpecificOutput.permissionDecision // "none"' 2>/dev/null; }

check() {
  local name="$1" actual="$2" expected="$3"
  if [ "$actual" = "$expected" ]; then
    printf '  ok    %s\n' "$name"; PASSED=$((PASSED + 1))
  else
    printf '  FAIL  %s\n        expected %s, got %s\n' "$name" "$expected" "$actual"; FAILED=$((FAILED + 1))
  fi
}

echo "-- preconditions"
check "shell answers" "$(omarchy-shell shell ping 2>/dev/null)" "ok"
check "airlock target registered" "$(omarchy-shell airlock count 2>/dev/null)" "0"

echo
echo "-- rules decide without a human"
out="$(payload Bash 'git status' | "$HOOK" claude)"
check "git status is auto-allowed" "$(decision_of "$out")" "allow"

out="$(payload Bash 'rm -rf /' | "$HOOK" claude)"
check "rm -rf / is auto-denied" "$(decision_of "$out")" "deny"

out="$(payload Bash 'ls -la' | "$HOOK" claude)"
check "ls is auto-allowed" "$(decision_of "$out")" "allow"

check "auto-decided requests never touch the queue" "$(omarchy-shell airlock count 2>/dev/null)" "0"

echo
echo "-- a request with no matching rule waits for a human"
payload Bash 'npm publish' > /tmp/airlock-e2e-payload.json
"$HOOK" claude < /tmp/airlock-e2e-payload.json > /tmp/airlock-e2e-out.json 2>/dev/null &
HOOK_PID=$!
for _ in $(seq 1 40); do
  [ "$(omarchy-shell airlock count 2>/dev/null)" = "1" ] && break
  sleep 0.1
done
check "the request is queued" "$(omarchy-shell airlock count 2>/dev/null)" "1"
check "status names it" "$(omarchy-shell airlock status 2>/dev/null | grep -c 'npm publish')" "1"
check "the hook is still blocked" "$(kill -0 $HOOK_PID 2>/dev/null && echo blocked || echo exited)" "blocked"

omarchy-shell airlock decide allow >/dev/null 2>&1
wait $HOOK_PID
check "the answer reaches the agent" "$(decision_of "$(cat /tmp/airlock-e2e-out.json)")" "allow"
check "the queue drains" "$(omarchy-shell airlock count 2>/dev/null)" "0"

echo
echo "-- denying reaches the agent too"
"$HOOK" claude < /tmp/airlock-e2e-payload.json > /tmp/airlock-e2e-out.json 2>/dev/null &
HOOK_PID=$!
for _ in $(seq 1 40); do
  [ "$(omarchy-shell airlock count 2>/dev/null)" = "1" ] && break
  sleep 0.1
done
omarchy-shell airlock decide deny >/dev/null 2>&1
wait $HOOK_PID
check "denial reaches the agent" "$(decision_of "$(cat /tmp/airlock-e2e-out.json)")" "deny"
check "a denial carries a reason" "$(jq -r '.hookSpecificOutput.permissionDecisionReason | length > 0' /tmp/airlock-e2e-out.json 2>/dev/null)" "true"

echo
echo "-- an abandoned agent withdraws its own request"
"$HOOK" claude < /tmp/airlock-e2e-payload.json > /dev/null 2>&1 &
HOOK_PID=$!
for _ in $(seq 1 40); do
  [ "$(omarchy-shell airlock count 2>/dev/null)" = "1" ] && break
  sleep 0.1
done
check "queued before the agent dies" "$(omarchy-shell airlock count 2>/dev/null)" "1"
kill -TERM $HOOK_PID 2>/dev/null
wait $HOOK_PID 2>/dev/null
for _ in $(seq 1 30); do
  [ "$(omarchy-shell airlock count 2>/dev/null)" = "0" ] && break
  sleep 0.1
done
check "the card is withdrawn" "$(omarchy-shell airlock count 2>/dev/null)" "0"

echo
echo "-- the panel answers one specific request, not just the oldest"
"$HOOK" claude < /tmp/airlock-e2e-payload.json > /tmp/airlock-e2e-out.json 2>/dev/null &
HOOK_PID=$!
for _ in $(seq 1 40); do
  [ "$(omarchy-shell airlock count 2>/dev/null)" = "1" ] && break
  sleep 0.1
done
req_id="$(jq -r '.entries[0].id' "$HOME/.local/state/omarchy/airlock/queue.json" 2>/dev/null)"
check "the published queue carries an id" "$([ -n "$req_id" ] && echo yes || echo no)" "yes"
check "an unknown id is refused" "$(omarchy-shell airlock decideId nope allow 2>/dev/null)" "unknown"
check "a bad decision is refused" "$(omarchy-shell airlock decideId "$req_id" maybe 2>/dev/null)" "error: decision must be allow or deny"
check "the request survived both refusals" "$(omarchy-shell airlock count 2>/dev/null)" "1"
omarchy-shell airlock decideId "$req_id" allow >/dev/null 2>&1
wait $HOOK_PID
check "answering by id reaches the agent" "$(decision_of "$(cat /tmp/airlock-e2e-out.json)")" "allow"

echo
echo "-- always-allow writes a rule that decides the next one on its own"
RULES="$HOME/.config/omarchy/airlock/rules.json"
cp "$RULES" /tmp/airlock-rules-backup.json
rules_before="$(jq '.rules | length' "$RULES" 2>/dev/null)"
"$HOOK" claude < /tmp/airlock-e2e-payload.json > /dev/null 2>&1 &
HOOK_PID=$!
for _ in $(seq 1 40); do
  [ "$(omarchy-shell airlock count 2>/dev/null)" = "1" ] && break
  sleep 0.1
done
req_id="$(jq -r '.entries[0].id' "$HOME/.local/state/omarchy/airlock/queue.json" 2>/dev/null)"
omarchy-shell airlock alwaysAllow "$req_id" >/dev/null 2>&1
wait $HOOK_PID
check "exactly one rule was added" "$(( $(jq '.rules | length' "$RULES" 2>/dev/null) - rules_before ))" "1"
check "the new rule is anchored to that exact command" "$(jq -r '.rules[-1].match' "$RULES" 2>/dev/null)" "^npm publish$"
sleep 1
out="$("$HOOK" claude < /tmp/airlock-e2e-payload.json)"
check "the same request now decides itself" "$(decision_of "$out")" "allow"
check "and never reaches the queue" "$(omarchy-shell airlock count 2>/dev/null)" "0"
cp /tmp/airlock-rules-backup.json "$RULES"
rm -f /tmp/airlock-rules-backup.json
sleep 1

echo
echo "-- allow all clears the whole queue at once"
for n in 1 2 3; do
  "$HOOK" claude < /tmp/airlock-e2e-payload.json > "/tmp/airlock-e2e-all-$n.json" 2>/dev/null &
  sleep 0.3
done
for _ in $(seq 1 40); do
  [ "$(omarchy-shell airlock count 2>/dev/null)" = "3" ] && break
  sleep 0.1
done
check "three are waiting" "$(omarchy-shell airlock count 2>/dev/null)" "3"
omarchy-shell airlock allowAll >/dev/null 2>&1
wait
check "the queue is empty" "$(omarchy-shell airlock count 2>/dev/null)" "0"
check "all three agents were answered" "$(cat /tmp/airlock-e2e-all-1.json /tmp/airlock-e2e-all-2.json /tmp/airlock-e2e-all-3.json 2>/dev/null | grep -c '"permissionDecision": "allow"')" "3"
rm -f /tmp/airlock-e2e-all-*.json

echo
echo "-- failure is a pass-through, never an approval"
# omarchy-shell is installed in /usr/bin as well as /usr/share/omarchy/bin, so
# hiding it means building a PATH that has the hook's other tools and nothing
# else -- not just dropping one directory.
STUB_BIN="$(mktemp -d)"
for tool in env bash sh jq sed date awk mktemp rm cat sleep; do
  src="$(command -v "$tool" 2>/dev/null)" && ln -sf "$src" "$STUB_BIN/$tool"
done
# Fed from a file, not a pipe: the hook returns before reading stdin when
# omarchy-shell is missing, and a pipeline's producer taking SIGPIPE would
# mask the hook's own exit status under pipefail.
payload Bash 'npm publish' > /tmp/airlock-e2e-stub.json
out="$(PATH="$STUB_BIN" AIRLOCK_TIMEOUT=1 "$HOOK" claude < /tmp/airlock-e2e-stub.json 2>/dev/null)"
check "unreachable shell prints nothing" "$(printf '%s' "$out" | wc -c)" "0"
PATH="$STUB_BIN" AIRLOCK_TIMEOUT=1 "$HOOK" claude < /tmp/airlock-e2e-stub.json >/dev/null 2>&1
check "unreachable shell still exits clean" "$?" "0"
rm -f /tmp/airlock-e2e-stub.json
rm -rf "$STUB_BIN"

out="$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"npm publish"},"cwd":"/x","permission_mode":"bypassPermissions"}' | "$HOOK" claude)"
check "bypassPermissions is left alone" "$(printf '%s' "$out" | wc -c)" "0"

out="$(printf '%s' 'not json at all' | "$HOOK" claude 2>/dev/null)"
check "malformed input passes through" "$(printf '%s' "$out" | wc -c)" "0"

out="$(printf '%s' '' | "$HOOK" claude 2>/dev/null)"
check "empty input passes through" "$(printf '%s' "$out" | wc -c)" "0"

check "nothing was left in the queue" "$(omarchy-shell airlock count 2>/dev/null)" "0"

rm -f /tmp/airlock-e2e-payload.json /tmp/airlock-e2e-out.json
echo
if [ "$FAILED" -eq 0 ]; then echo "all $PASSED checks passed"; else echo "$FAILED of $((PASSED + FAILED)) checks FAILED"; exit 1; fi
