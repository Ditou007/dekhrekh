#!/usr/bin/env bash
# Runs the built panel (or, with `cli ...`, the CLI) against made-up sessions, usage and a fake
# server, for screenshots.
# Nothing real is read except memory, and CI for two public repos. Run ./build.sh first.
# Quit the installed Dekhrekh before running, or you will see two panels. Ctrl-C to stop.
# For recordings, DEMO_FLIP_AFTER=<seconds> starts the waiting session as busy and flips it to
# waiting on a permission prompt after that many seconds, so the change happens on camera.
# The office window opens too; DEMO_OFFICE=0 leaves it closed.
set -euo pipefail
cd "$(dirname "$0")/.."

D="$(mktemp -d)"
PORT=8765
PIDS=()
FLIP_AFTER="${DEMO_FLIP_AFTER:-0}"
WAIT_MESSAGE="Claude needs your permission to use Bash"
FLIP_SESSION_FILE=""
FLIP_SID=""
cleanup() { { kill "${PIDS[@]}"; wait; } 2>/dev/null || true; rm -rf "$D"; }
trap cleanup EXIT

mkdir -p "$D/claude/sessions" "$D/state/statusline" "$D/state/notify" "$D/state/claims" "$D/server"
now=$(date +%s)

# name | folder | status | context left % | claim | what its transcript shows (see write_transcript)
sessions=(
  "Checkout flow: payment retries|~/code/shop-api|waiting|61|shop-api: fix/payment-retry - retry and idempotency keys|publish"
  "Search ranking experiment|~/code/search|busy|38|search: exp/bm25-tuning - ranking weights|tests-red"
  "Release notes for v2.4|~/code/web|busy|17||helpers"
  "Flaky e2e on CI|~/code/web|idle|72|web: ci/e2e-retries - Playwright retries|question"
  "Docs site migration|~/code/docs|busy|54|docs: chore/astro-5 - move to Astro 5|ship"
  "Rate limiter design|~/code/gateway|busy|83||edit"
)
TRANSCRIPTS="$D/claude/projects/demo"
mkdir -p "$TRANSCRIPTS"

# A short made-up transcript per session, so the stage line and the office have something to show.
write_transcript() {
  python3 - "$1" "$2" <<'PY'
import json, sys, time, os
path, kind = sys.argv[1], sys.argv[2]
lines, n = [], [0]
def call(name, inp, result=None, error=False):
    n[0] += 1
    tid = f"toolu_{n[0]}"
    lines.append({"type": "assistant", "isSidechain": False,
                  "message": {"content": [{"type": "tool_use", "id": tid, "name": name, "input": inp}]}})
    if result is not None:
        lines.append({"type": "user", "isSidechain": False,
                      "message": {"content": [{"type": "tool_result", "tool_use_id": tid, "content": result, "is_error": error}]}})
def todos(items):
    call("TodoWrite", {"todos": [{"content": c, "activeForm": a, "status": s} for c, a, s in items]}, "ok")
def ask(text):
    lines.append({"type": "user", "isSidechain": False, "message": {"role": "user", "content": text}})
ask({"publish": "Ship the retry fix to the client package once tests pass",
     "tests-red": "Try BM25 tuning on the title field and report recall",
     "helpers": "Draft the v2.4 release notes from merged PRs",
     "question": "Find out why checkout.spec is flaky on CI",
     "ship": "Finish the Astro 5 move and push it",
     "edit": "Sketch a token-bucket limiter for the gateway"}.get(kind, "Carry on"))
def say(text):
    lines.append({"type": "assistant", "isSidechain": False, "message": {"content": [{"type": "text", "text": text}]}})
if kind == "publish":
    todos([("Add idempotency keys", "Adding idempotency keys", "completed"),
           ("Retry with backoff", "Retrying with backoff", "completed"),
           ("Handle duplicate webhooks", "Handling duplicate webhooks", "completed"),
           ("Publish the client package", "Publishing the client package", "in_progress"),
           ("Update the runbook", "Updating the runbook", "pending"),
           ("Open the PR", "Opening the PR", "pending")])
    call("Bash", {"command": "npm test"}, "42 passing")
    call("Bash", {"command": "npm publish --tag next"})
elif kind == "tests-red":
    for i, (subject, active) in enumerate([("Baseline BM25 run", "Running the baseline"), ("Tune k1 and b", "Tuning k1 and b"),
            ("Field boosts for titles", "Adding title boosts"), ("Re-rank with click data", "Re-ranking with clicks"),
            ("Add retry tests", "Adding retry tests"), ("Write up results", "Writing up results"),
            ("Open the PR", "Opening the PR")], start=1):
        call("TaskCreate", {"subject": subject, "activeForm": active}, f"Task #{i} created successfully: {subject}")
    for i in range(1, 5):
        call("TaskUpdate", {"taskId": str(i), "status": "completed"}, "Updated")
    call("TaskUpdate", {"taskId": "5", "status": "in_progress"}, "Updated")
    call("Edit", {"file_path": "/x/ranking/score.py"}, "ok")
    call("Bash", {"command": "pytest tests/ranking -q"}, "2 failed, 31 passed", error=True)
elif kind == "helpers":
    call("Read", {"file_path": "/x/CHANGELOG.md"}, "...")
    call("Agent", {"description": "Collect merged PRs since v2.3"}, None)
    call("Agent", {"description": "Draft migration notes"}, None)
    call("Edit", {"file_path": "/x/CHANGELOG.md"}, "ok")
elif kind == "question":
    call("Bash", {"command": "npx playwright test checkout.spec.ts"}, "1 flaky", error=False)
    say("The checkout spec fails about one run in eight, always on the payment iframe. "
        "Should I raise its retry count to 3, or quarantine it until the iframe wait is fixed?")
elif kind == "ship":
    todos([(f"Step {i}", f"Doing step {i}", "completed") for i in range(1, 8)])
    call("Bash", {"command": "git add -A && git commit -m 'Move to Astro 5'"}, "ok")
    call("Bash", {"command": "git push -u origin chore/astro-5"}, None)
elif kind == "edit":
    call("Grep", {"pattern": "rateLimit"}, "...")
    call("Read", {"file_path": "/x/gateway/limiter.go"}, "...")
    call("Edit", {"file_path": "/x/gateway/limiter.go"}, "ok")
    call("Read", {"file_path": "/x/gateway/limiter_test.go"}, "...")
with open(path, "w") as f:
    for l in lines: f.write(json.dumps(l) + "\n")
if kind == "helpers":
    sub = path[:-len(".jsonl")] + "/subagents"
    os.makedirs(sub, exist_ok=True)
    for i, d in enumerate(["Collect merged PRs since v2.3", "Draft migration notes"]):
        json.dump({"description": d, "pickedEffortModel": ["claude-sonnet-5-5", "claude-haiku-4-5"][i]}, open(f"{sub}/agent-{i}.meta.json", "w"))
        step = [{"name": "Bash", "input": {"command": "gh pr list --state merged --limit 40"}},
                {"name": "Write", "input": {"file_path": "/x/docs/migration-v2.4.md"}}][i]
        open(f"{sub}/agent-{i}.jsonl", "w").write(json.dumps({"type": "assistant", "isSidechain": True,
            "message": {"content": [dict(type="tool_use", id=f"s{i}", **step)]}}) + "\n")
PY
}
i=0
for row in "${sessions[@]}"; do
  IFS='|' read -r name folder status ctx claim story <<< "$row"
  sleep 3600 & PIDS+=($!)
  sid="demo-$i"
  if [ "$status" = waiting ] && [ "$FLIP_AFTER" != 0 ] && [ -z "$FLIP_SID" ]; then
    status=busy
    FLIP_SID="$sid"
    FLIP_SESSION_FILE="$D/claude/sessions/$!.json"
  fi
  cat > "$D/claude/sessions/$!.json" <<EOF
{"pid": $!, "sessionId": "$sid", "name": "$name", "cwd": "${folder/#\~/$HOME}", "status": "$status",
 "kind": "interactive", "statusUpdatedAt": $(( (now - 60 * (i + 2)) * 1000 ))}
EOF
  write_transcript "$TRANSCRIPTS/$sid.jsonl" "$story"
  cat > "$D/state/statusline/$sid.json" <<EOF
{"session_id": "$sid", "transcript_path": "$TRANSCRIPTS/$sid.jsonl", "context_window": {"remaining_percentage": $ctx},
 "model": {"id": "claude-opus-5-5", "display_name": "Opus 5.5"}, "effort": {"level": "$([ $((i % 2)) = 0 ] && echo high || echo xhigh)"},
 "rate_limits": {"five_hour": {"used_percentage": 46, "resets_at": $(( now + 2 * 3600 + 900 ))},
                 "seven_day": {"used_percentage": 58, "resets_at": $(( now + 3 * 86400 ))}},
 "widget_profile": "work", "widget_ts": $now}
EOF
  [ -n "$claim" ] && echo "{\"note\": \"$claim\", \"cwd\": \"${folder/#\~/$HOME}\", \"ts\": $now}" > "$D/state/claims/$sid.json"
  [ "$status" = waiting ] && echo "{\"message\": \"$WAIT_MESSAGE\", \"ts\": $now}" > "$D/state/notify/$sid.json"
  i=$((i + 1))
done

# A morning's worth of timeline, so the office's "On the floor today" pane has something to show.
python3 - "$D/state/office-timeline.json" "$now" <<'PY'
import json, sys
path, now = sys.argv[1], int(sys.argv[2])
ev = [(95, "Bea", "project:docs#0", "started work in docs", "info"),
      (80, "Asha", "project:search#0", "planned 7 tasks", "info"),
      (64, "Bea", "project:docs#0", "finished task 7/7: Fix the sidebar links", "pass"),
      (52, "Sana", "project:web#0", "gave Mo a job: Draft migration notes (Haiku 4.5)", "work"),
      (51, "Sana", "project:web#0", "gave Sol a job: Collect merged PRs since v2.3 (Sonnet 5.5)", "work"),
      (40, "CI", None, "homebrew: Documentation failed on rubocops-patches", "fail"),
      (31, "Asha", "project:search#0", "tests failed (pytest tests/ranking -q)", "fail"),
      (22, "Bea", "project:docs#0", "started shipping (git push -u origin chore/astro-5)", "work"),
      (9, "Tomas", "project:web#1", "asked you: Should I raise its retry count to 3?", "needs"),
      (2, "Noor", "project:shop-api#0", "needs your permission: Bash: npm publish --tag next", "needs")]
json.dump([{"id": f"00000000-0000-0000-0000-{i:012d}", "at": now - m * 60, "who": w, "lookSeed": s, "text": t, "kind": k}
           for i, (m, w, s, t, k) in enumerate(ev)], open(path, "w"))
PY

cat > "$D/server/status" <<EOF
{"node": {"mem_used_gb": 11.2, "mem_total_gb": 32, "load1": 2.1, "disk_pct": 41, "uptime_h": 312},
 "cores": 8, "temp_c": 61, "containers": {"down": []},
 "guests": [
   {"id": 101, "name": "ci-runner", "type": "qemu", "status": "running", "mem_gb": 6.1, "maxmem_gb": 12, "host_cpu_pct": 18},
   {"id": 102, "name": "postgres", "type": "lxc", "status": "running", "mem_gb": 2.4, "maxmem_gb": 4, "host_cpu_pct": 3},
   {"id": 103, "name": "media", "type": "lxc", "status": "running", "mem_gb": 1.2, "maxmem_gb": 4, "host_cpu_pct": 1}
 ]}
EOF
(cd "$D/server" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1) & PIDS+=($!)

cat > "$D/config.json" <<EOF
{"stateDir": "$D/state",
 "profiles": [{"name": "work", "title": "Work", "claudeDir": "$D/claude"}],
 "repos": [{"label": "gh cli", "repo": "cli/cli"}, {"label": "homebrew", "repo": "Homebrew/brew"}],
 "server": {"title": "Home server", "url": "http://127.0.0.1:$PORT/status", "cores": 8}}
EOF

# `tools/demo.sh cli <args>` runs the CLI against the demo instead of opening the panel.
if [ "${1:-}" = cli ]; then
  shift
  DEKHREKH_CONFIG="$D/config.json" build/dekhrekh "$@"
  exit
fi

if [ -n "$FLIP_SID" ]; then
  (
    sleep "$FLIP_AFTER"
    t=$(date +%s)
    sed -i '' -e 's/"status": "busy"/"status": "waiting"/' \
      -e "s/\"statusUpdatedAt\": [0-9]*/\"statusUpdatedAt\": $(( t * 1000 ))/" "$FLIP_SESSION_FILE"
    echo "{\"message\": \"$WAIT_MESSAGE\", \"ts\": $t}" > "$D/state/notify/$FLIP_SID.json"
  ) & PIDS+=($!)
fi

echo "demo running from $D (Ctrl-C to stop)"
# A launch argument overrides the saved setting for this run only.
DEKHREKH_CONFIG="$D/config.json" build/Dekhrekh.app/Contents/MacOS/Dekhrekh \
  -displayMode "$([ "${DEMO_OFFICE:-1}" = 0 ] && echo widget || echo both)"
