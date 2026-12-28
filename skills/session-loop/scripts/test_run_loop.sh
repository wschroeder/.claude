#!/usr/bin/env bash
#
# Exercises run-loop.sh against a stub `claude`, so the loop's decisions are
# tested without spending anything. The stub imitates the two things the
# driver actually reads back: the JSON summary on stdout, and what the
# session did to the repository.
#
# There is no iteration cap, so every scenario has to reach a real stop
# condition on its own — a session that blocks, empties the handoff, commits
# nothing, or fails. A stub that just kept committing would loop forever, which
# is the whole point: nothing arbitrary bounds the run.
#
# Run: bash test_run_loop.sh

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOOP="$HERE/run-loop.sh"
PASS=0
FAIL=0

check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    printf 'ok   %s\n' "$name"; PASS=$((PASS + 1))
  else
    printf 'FAIL %s (expected %s, got %s)\n' "$name" "$expected" "$actual"; FAIL=$((FAIL + 1))
  fi
}

# A repo with one commit, a handoff, and a stub claude on PATH whose behavior
# for the run is set by STUB_MODE.
new_fixture() {
  ROOT="$(mktemp -d)"
  REPO="$ROOT/repo"
  mkdir -p "$REPO" "$ROOT/bin"
  # The driver's default logs directory hangs off $HOME.
  export HOME="$ROOT/home"
  git -C "$REPO" init -q
  git -C "$REPO" config user.email test@example.com
  git -C "$REPO" config user.name Test
  echo "start" > "$REPO/file.txt"
  echo "Continue the work." > "$REPO/HANDOFF.md"
  # Ignored by git, the way the skill requires, through .gitignore here; the
  # skill's other choice, .git/info/exclude, ignores it the same way. The loop
  # rewrites this file every iteration, and a tracked one would make every
  # finished session look like unfinished work. Tracking it here would also let the dirty-tree check stand
  # in for guards that have to hold on their own in real use.
  echo "/HANDOFF.md" > "$REPO/.gitignore"
  git -C "$REPO" add -A
  git -C "$REPO" commit -qm "initial"

  cat > "$ROOT/bin/claude" <<'STUB'
#!/usr/bin/env bash
# Stub Claude. Reads STUB_MODE; imitates a session's effect on the repo and
# prints the JSON summary the real `claude -p --output-format json` prints.
# Keeps the prompt it was handed, so the contract with the child session can
# be asserted rather than assumed.
# The evaluator is a second call against the same binary, and the flag that
# makes it a reader, denying Edit, is what tells the two apart. It has to be
# handled before the builder branches below, because those commit, and an
# evaluator that committed would make every gate the loop has meaningless.
case " $* " in
  *" --disallowed-tools Edit "*)
    printf '%s\n' "$2" > "$STUB_EVAL_PROMPT_FILE"
    printf '%s\n' "$*" > "$STUB_EVAL_ARGV_FILE"
    n=$(( $(cat "$STUB_EVAL_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_EVAL_COUNT_FILE"
    if [ -n "${STUB_EVAL_LIMIT_FIRST:-}" ] && [ "$n" -eq 1 ]; then
      case " $* " in *" stream-json "*) echo '{"type":"system","subtype":"init"}' ;; esac
      printf '{"type":"result","subtype":"success","is_error":true,"num_turns":16,"terminal_reason":"api_error","api_error_status":429,"result":"You\u0027ve hit your session limit \u00b7 resets %s (America/Chicago)"}\n' "$STUB_RESET_AT"
      exit 1
    fi
    # STUB_ANSWER_FIRST lets a run go FAIL then PASS, which is the only way to
    # see whether findings are cleared once they stop being found.
    if [ -n "${STUB_ANSWER_FIRST:-}" ] && [ "$n" -eq 1 ]; then
      V="$STUB_ANSWER_FIRST"
    else
      V="${STUB_ANSWER:-PASS}"
    fi
    # @N@ becomes the review's number, so each review can name a different file
    # and the same-file bound never fires.
    V="${V//@N@/$n}"
    # A reviewer that started a background command gets a second turn when the
    # command finishes, and each turn ends in its own result. The real CLI
    # prints every one under stream-json and only the last under json, which
    # STUB_EVAL_FOLLOWUP imitates.
    python3 - "$V" "${STUB_EVAL_FOLLOWUP:-}" "$*" <<'EVALOUT'
import json, sys
answer, followup, argv = sys.argv[1:]
results = [answer] + ([followup] if followup else [])
events = [{"type": "result", "is_error": False, "num_turns": 3,
           "terminal_reason": "completed", "total_cost_usd": 0.28,
           "result_index": n, "result": text} for n, text in enumerate(results)]
if " stream-json " in " %s " % argv:
    print(json.dumps({"type": "system", "subtype": "init"}))
    for event in events:
        print(json.dumps(event))
else:
    print(json.dumps(events[-1]))
EVALOUT
    exit 0 ;;
esac

printf '%s\n' "$2" > "$STUB_PROMPT_FILE"
case "${STUB_MODE:-commit}" in
  commit)
    echo "$RANDOM" >> file.txt
    echo "Continue the work, again." > HANDOFF.md
    git add -A && git commit -qm "stub: did a unit of work"
    ;;
  runs)
    # Several real units of work, then a question. Used to show the loop runs
    # session after session with nothing capping it, stopping only when a
    # session writes BLOCKED. STUB_RUNS says which unit finally raises it, so a
    # value past the old five-iteration default proves no count bounds the run.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    echo "$RANDOM" >> file.txt
    if [ "$n" -ge "${STUB_RUNS:-3}" ]; then
      printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
    else
      echo "Continue the work, again." > HANDOFF.md
    fi
    git add -A && git commit -qm "stub: unit $n"
    ;;
  blocked)
    # Commits real work, then blocks — a session that got somewhere before it
    # hit the question. The handoff is gitignored, so it commits a file too.
    # Past STUB_BLOCKED_COMMITS sessions it commits nothing, so a run that
    # never stops sending it back ends on "changed nothing" instead of hanging.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
    if [ "$n" -le "${STUB_BLOCKED_COMMITS:-1000}" ]; then
      echo "$RANDOM" >> file.txt
      git add -A && git commit -qm "stub: blocked"
    fi
    ;;
  amendwork)
    # Finishes the unfinished commit it was handed rather than adding one: the
    # shape that makes HEAD_BEFORE unreachable, and the reason the record names
    # a range instead of leaving the commits to be found by their timestamps.
    echo "$RANDOM" >> file.txt
    printf 'BLOCKED: the amend landed.\nrest of handoff\n' > HANDOFF.md
    git add -A
    GIT_COMMITTER_DATE="2026-08-16T12:05:00" git commit -q --amend --no-edit
    ;;
  done)
    # Finishes the work: commits, then writes DONE on the first line. On a later
    # call — reached only by code that does not yet recognise DONE — it commits
    # nothing, so such a run halts on "changed nothing" rather than spinning,
    # and the test fails cleanly instead of hanging.
    if head -n1 HANDOFF.md | grep -q '^DONE'; then
      :
    else
      echo "$RANDOM" >> file.txt
      printf 'DONE\nnothing left to do\n' > HANDOFF.md
      git add -A && git commit -qm "stub: finished the work"
    fi
    ;;
  donethenfix)
    # Declares the work finished, then — if it is asked again — commits a fix and
    # declares it finished a second time. This is the shape a run takes when the
    # reviewer catches something on the very last commit.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    echo "$RANDOM" >> file.txt
    printf 'DONE\nnothing left to do\n' > HANDOFF.md
    git add -A && git commit -qm "stub: call $n, says it is finished"
    ;;
  alwaysdone)
    # Says it is finished every single time, however often it is sent back. The
    # bound on re-sends is the only thing that ends a run like this.
    echo "$RANDOM" >> file.txt
    printf 'DONE\nnothing left to do\n' > HANDOFF.md
    git add -A && git commit -qm "stub: insists it is finished"
    ;;
  prosefix)
    # A unit of code, then a session that answers a finding by fixing only
    # words: a comment in that code and a line in a document. With
    # STUB_PROSE_ALSO_CODE set, the second session changes a line of code too.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -eq 1 ]; then
      printf 'x = 1\n// keep\n' > util.js
      echo "Continue the work, again." > HANDOFF.md
      git add -A && git commit -qm "stub: code"
    else
      printf 'x = 1\n// keep: the reviewer asked for this wording\n' > util.js
      [ -n "${STUB_PROSE_ALSO_CODE:-}" ] && printf 'y = 2\n' >> util.js
      echo "The rule, stated again." > notes.md
      printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
      git add -A && git commit -qm "stub: words"
    fi
    ;;
  nothing) : ;;
  handoffonly)
    # Writes a review finding into the handoff and commits nothing, every time.
    # The handoff is ignored by git, so only the driver's own reading of it can
    # see the change. A fourth call is reached only by a driver that never
    # stops, and BLOCKED ends the test there rather than letting it hang.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -ge 4 ]; then
      printf 'BLOCKED: the driver never stopped.\nrest of handoff\n' > HANDOFF.md
    else
      printf 'Continue the work.\nFinding %s: fix the off-by-one.\n' "$n" > HANDOFF.md
    fi
    ;;
  handoffthendone)
    # A clean pass: the first session finds nothing to fix and rewrites the
    # handoff, and the second finds nothing either and says DONE. Neither
    # commits. A third call is reached only by a driver that never stops.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    case "$n" in
      1) printf 'Continue the pass.\nPage 7 of 28 is clean.\n' > HANDOFF.md ;;
      2) printf 'DONE: the pass made no fix\n' > HANDOFF.md ;;
      *) printf 'BLOCKED: the driver never stopped.\nrest of handoff\n' > HANDOFF.md ;;
    esac
    ;;
  tickonly)
    # A pass that finds nothing to fix ticks one more page each call and
    # commits nothing. The fourth call finishes.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -ge 4 ]; then
      printf 'DONE: the pass made no fix\n' > HANDOFF.md
    else
      { echo "Continue the pass."
        for k in 1 2 3; do
          if [ "$k" -le "$n" ]; then echo "- [x] page $k"; else echo "- [ ] page $k"; fi
        done; } > HANDOFF.md
    fi
    ;;
  handoffdirty)
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    echo "$RANDOM" > unsaved.txt
    printf 'DONE\nnothing left to do\n' > HANDOFF.md
    ;;
  handoffthencommit)
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -eq 1 ]; then
      printf 'Continue the work.\nFinding: fix the off-by-one.\n' > HANDOFF.md
    else
      echo "$RANDOM" >> file.txt
      printf 'DONE\nnothing left to do\n' > HANDOFF.md
      git add -A && git commit -qm "stub: fixed the finding"
    fi
    ;;
  handoffcommithandoff)
    # A finding, its fix, a second finding, and its fix: the handoff-only
    # sessions are never next to each other.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    case "$n" in
      1|3) printf 'Continue the work.\nFinding %s: fix the off-by-one.\n' "$n" > HANDOFF.md ;;
      2) echo "$RANDOM" >> file.txt
         echo "Continue the work, again." > HANDOFF.md
         git add -A && git commit -qm "stub: fixed the first finding" ;;
      *) echo "$RANDOM" >> file.txt
         printf 'DONE\nnothing left to do\n' > HANDOFF.md
         git add -A && git commit -qm "stub: fixed the second finding" ;;
    esac
    ;;
  handoffboardhandoff)
    # The card moved between the two handoff-only sessions keeps them from
    # counting as two in a row.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    case "$n" in
      1|3) printf 'Continue the work.\nFinding %s: fix the off-by-one.\n' "$n" > HANDOFF.md ;;
      2) echo '[{"id":"t-1","status":"in_progress"}]' > "$STUB_BOARD_FILE" ;;
      *) echo "$RANDOM" >> file.txt
         printf 'DONE\nnothing left to do\n' > HANDOFF.md
         git add -A && git commit -qm "stub: fixed the findings" ;;
    esac
    ;;
  walkonly)
    # Walks one more demo step each call, records it in the gitignored walk
    # record its handoff names, and commits nothing. The fourth call finishes.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    walk="${STUB_WALK:-.plans/walk/record.txt}"
    if [ "$n" -ge 4 ]; then
      printf 'BLOCKED: the walk is finished.\nWALK: %s\n' "$walk" > HANDOFF.md
    else
      echo "step $n matched" >> "$walk"
      printf 'Continue the walk.\nWALK: %s\nWalked %s.\n' "$walk" "$n" > HANDOFF.md
    fi
    ;;
  walkstalled)
    # Rewrites the handoff each call, names the walk record, and adds no step.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -ge 4 ]; then
      printf 'BLOCKED: the driver never stopped.\nWALK: .plans/walk/record.txt\n' > HANDOFF.md
    else
      printf 'Continue the walk.\nWALK: .plans/walk/record.txt\nTried %s.\n' "$n" > HANDOFF.md
    fi
    ;;
  walkswitch)
    # Names a new walk record on every handoff and adds no step to the one the
    # handoff it was given named.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -ge 4 ]; then
      printf 'BLOCKED: the driver never stopped.\n' > HANDOFF.md
    else
      echo "step 1 matched" > ".plans/walk/record-$n.txt"
      printf 'Continue the walk.\nWALK: .plans/walk/record-%s.txt\n' "$n" > HANDOFF.md
    fi
    ;;
  statusonly)
    # Moves a card on the board and commits nothing, the way a session does
    # when it sends a card back to build. Its second call changes nothing at
    # all. A third call is reached only by a driver that never stops, and
    # BLOCKED ends the test there rather than letting it hang.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -eq 1 ]; then
      echo '[{"id":"t-1","status":"in_progress"}]' > "$STUB_BOARD_FILE"
    elif [ "$n" -ge 3 ]; then
      printf 'BLOCKED: the driver never stopped.\nrest of handoff\n' > HANDOFF.md
    fi
    ;;
  amendonly)
    # Rewrites the last commit without changing one byte of the code, every time
    # it is called. Sessions may now amend the unfinished commit an earlier one
    # left, so this is a shape the loop can really produce: a session that picked
    # the work up, got nowhere, and re-committed it. Each call moves the committer
    # date on, because git reuses the identical commit object when an amend lands
    # inside the same second — measured — and this has to be the case where HEAD
    # really does move, or it proves nothing about watching the tree instead.
    # The BLOCKED escape is only so a driver that never notices terminates the
    # test rather than hanging; reaching it at all is the failure.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -ge 4 ]; then
      printf 'BLOCKED: the driver never noticed.\nrest of handoff\n' > HANDOFF.md
    else
      GIT_COMMITTER_DATE="2026-08-16T12:0$n:00" \
        git -C "${STUB_AMEND_REPO:-.}" commit -q --amend --no-edit
    fi
    ;;
  otherrepo)
    # Commits only in a second repository, the shape of a session building a
    # library the app installs, and leaves this one and its handoff untouched.
    # On the next call it raises a question, so a driver that counts the other
    # repository's commit as progress stops there, blocked.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -eq 1 ]; then
      echo "$RANDOM" >> "$STUB_OTHER_REPO/lib.txt"
      git -C "$STUB_OTHER_REPO" add -A
      git -C "$STUB_OTHER_REPO" commit -qm "stub: library work"
      if [ -n "${STUB_OTHER_DIRT:-}" ]; then
        echo "half-written" > "$STUB_OTHER_REPO/half.txt"
      fi
    else
      printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
    fi
    ;;
  blockednocommit)
    # Raises a question and commits nothing, because it had nothing to commit:
    # the handoff is gitignored, so writing BLOCKED leaves the tree unchanged.
    printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
    ;;
  committhenblock)
    # Commits a unit of work, then on the next call raises a question with
    # nothing to commit, so the reviewer's findings on the first commit are
    # still waiting when the run stops.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -eq 1 ]; then
      echo "$RANDOM" >> file.txt
      echo "Continue the work, again." > HANDOFF.md
      git add -A && git commit -qm "stub: unit $n"
    else
      printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
    fi
    ;;
  blockeddirty)
    # Raises a question without committing the work it was in the middle of —
    # what a session does if it takes "stop where you are" to mean stopping
    # without a commit. The question goes in the handoff, the work stays in the
    # tree.
    echo "half-written" >> "${STUB_DIRT_REPO:-.}/file.txt"
    printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
    ;;
  blockedcommitdirty)
    # Commits some work, raises a question, and leaves more work uncommitted:
    # the reviewer still reads the commit, so findings can be pending while the
    # tree is dirty.
    echo "$RANDOM" >> file.txt
    git add -A && git commit -qm "stub: committed some of it"
    echo "half-written" >> "${STUB_DIRT_REPO:-.}/file.txt"
    printf 'BLOCKED: the operator has to pick a colour.\nrest of handoff\n' > HANDOFF.md
    ;;
  dirty)   echo "half-applied" >> "${STUB_DIRT_REPO:-.}/file.txt" ;;
  crash)   exit 3 ;;
  denied)
    echo "$RANDOM" >> file.txt
    git add -A && git commit -qm "stub: worked with tools denied"
    # Then block, so the uncapped loop stops once the denials have been surfaced
    # rather than committing forever.
    printf 'BLOCKED: nothing more to decide.\nrest of handoff\n' > HANDOFF.md
    printf '{"is_error":false,"num_turns":7,"terminal_reason":"completed","total_cost_usd":1.25,"permission_denials":[{"tool_name":"Bash"},{"tool_name":"Bash"},{"tool_name":"Write"}]}\n'
    exit 0
    ;;
  cutoff)
    # What a run that stopped part way looks like: work committed, the session
    # cut off, and the process still exits 0.
    echo "$RANDOM" >> file.txt
    git add -A && git commit -qm "stub: cut off part way"
    printf '{"is_error":false,"num_turns":3,"terminal_reason":"max_turns","total_cost_usd":9.0,"result":null}\n'
    exit 0
    ;;
  errored)
    echo "$RANDOM" >> file.txt
    git add -A && git commit -qm "stub: errored"
    printf '{"is_error":true,"num_turns":4,"terminal_reason":"completed","total_cost_usd":2.0}\n'
    exit 0
    ;;
  limitonce)
    # Hits the usage limit on the first call and does the work on the second:
    # the shape a run takes when the driver waits the limit out. The JSON and
    # the exit status are what claude wrote on 2026-09-13 at 02:17Z.
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    if [ "$n" -eq 1 ]; then
      printf '{"type":"result","subtype":"success","is_error":true,"num_turns":1,"terminal_reason":"api_error","api_error_status":429,"result":"You\u0027ve hit your session limit \u00b7 resets %s (America/Chicago)"}\n' "$STUB_RESET_AT"
      exit 1
    fi
    echo "$RANDOM" >> file.txt
    printf 'BLOCKED: nothing more to decide.\nrest of handoff\n' > HANDOFF.md
    git add -A && git commit -qm "stub: worked once the limit reset"
    ;;
  limitalways)
    n=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$STUB_COUNT_FILE"
    printf '{"type":"result","subtype":"success","is_error":true,"num_turns":1,"terminal_reason":"api_error","api_error_status":429,"result":"You\u0027ve hit your session limit \u00b7 resets %s (America/Chicago)"}\n' "$STUB_RESET_AT"
    exit 1
    ;;
  limitunreadable)
    printf '{"type":"result","subtype":"success","is_error":true,"num_turns":1,"terminal_reason":"api_error","api_error_status":429,"result":"You\u0027ve hit your session limit \u00b7 resets when it resets"}\n'
    exit 1
    ;;
  garbage)
    echo "$RANDOM" >> file.txt
    # Then block, so an unreadable summary does not stop the loop on its own but
    # the uncapped run still comes to rest.
    printf 'BLOCKED: nothing more to decide.\nrest of handoff\n' > HANDOFF.md
    git add -A && git commit -qm "stub: unreadable summary"
    printf 'this is not json\n'
    exit 0
    ;;
  emptyhandoff)
    # Commits, then leaves the next session nothing to work from.
    echo "$RANDOM" >> file.txt
    git add -A && git commit -qm "stub: committed then emptied the handoff"
    : > HANDOFF.md
    printf '{"is_error":false,"num_turns":5,"terminal_reason":"completed"}\n'
    exit 0
    ;;
esac
printf '{"is_error":false,"num_turns":7,"terminal_reason":"completed","total_cost_usd":1.25}\n'
STUB
  chmod +x "$ROOT/bin/claude"
  cat > "$ROOT/bin/sleep" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$STUB_SLEEP_FILE"
STUB
  chmod +x "$ROOT/bin/sleep"
  # A stand-in for bd, so no test reads or writes a real board.
  cat > "$ROOT/bin/bd" <<'STUB'
#!/usr/bin/env bash
[ "$*" = "list --all --json" ] || exit 1
cat "$STUB_BOARD_FILE"
STUB
  chmod +x "$ROOT/bin/bd"
  export STUB_BOARD_FILE="$ROOT/board.json"
  echo '[{"id":"t-1","status":"open"}]' > "$STUB_BOARD_FILE"
  export PATH="$ROOT/bin:$PATH"
  export STUB_SLEEP_FILE="$ROOT/sleeps.txt"
  # Two hours from now in the zone the limit names, written the way claude
  # writes it: "3:40pm", no leading zero.
  export STUB_RESET_AT="$(python3 -c '
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo
t = datetime.now(ZoneInfo("America/Chicago")) + timedelta(hours=2)
print(t.strftime("%I:%M%p").lstrip("0").lower())
')"
  export STUB_PROMPT_FILE="$ROOT/last-prompt.txt"
  export STUB_COUNT_FILE="$ROOT/stub-count.txt"
  export STUB_EVAL_PROMPT_FILE="$ROOT/last-eval-prompt.txt"
  export STUB_EVAL_ARGV_FILE="$ROOT/last-eval-argv.txt"
  export STUB_EVAL_COUNT_FILE="$ROOT/eval-count.txt"
}

drop_fixture() { rm -rf "$ROOT"; }

# The space in its name is there so the reviewer's prompt has to quote the path.
new_other_repo() {
  export STUB_OTHER_REPO="$ROOT/other repo"
  mkdir -p "$STUB_OTHER_REPO"
  git -C "$STUB_OTHER_REPO" init -q
  git -C "$STUB_OTHER_REPO" config user.email test@example.com
  git -C "$STUB_OTHER_REPO" config user.name Test
  echo "start" > "$STUB_OTHER_REPO/lib.txt"
  git -C "$STUB_OTHER_REPO" add -A
  git -C "$STUB_OTHER_REPO" commit -qm "initial"
}

# The reviewer is off by default, so the cases about it need --eval.
run_loop() { ( cd "$REPO" && "$LOOP" "$REPO" --eval "$@" ) > "$ROOT/out.txt" 2>&1; echo $?; }

# --- a case that names no --logs still writes inside its own fixture ---
#
# The driver falls back to $HOME/.claude/session-loop/<repo> when --logs is
# absent, and the fixture repo's basename is one a real repository also claims.
new_fixture
export STUB_MODE=blocked
status="$(run_loop)"
check "a run naming no --logs exits 0" 0 "$status"
check "its run summary landed under the fixture's own home" 1 \
  "$(ls "$ROOT/home/.claude/session-loop/repo"/run-*.json 2>/dev/null | wc -l | tr -d ' ')"
drop_fixture

# --- with no cap, the loop runs session after session and stops only on a real
#     exit condition, not on a count. Six units is past the old five-iteration
#     default, so a run that reaches the sixth proves nothing arbitrary bounded
#     it — the only thing that ends it is a session finally needing a person. ---
new_fixture
export STUB_MODE=runs
export STUB_RUNS=6
status="$(run_loop)"
check "an uncapped run exits 0 when a session finally blocks" 0 "$status"
check "every unit ran — six, past the old five-iteration default" 7 "$(git -C "$REPO" rev-list --count HEAD)"
grep -q "the handoff is blocked" "$ROOT/out.txt"
check "it stopped because a session needed the operator, not a counter" 0 $?
unset STUB_RUNS
drop_fixture

# --- a blocked handoff halts the NEXT iteration, not the current one ---
new_fixture
export STUB_MODE=blocked
status="$(run_loop)"
check "blocked handoff exits 0" 0 "$status"
check "blocked handoff stops after one session" 2 "$(git -C "$REPO" rev-list --count HEAD)"
grep -q "the handoff is blocked" "$ROOT/out.txt"
check "blocked reason is reported" 0 $?
drop_fixture

# --- a session that finishes everything writes DONE on the first line, and the
#     loop stops with success — not by treating a finished project as a session
#     that failed to commit ---
new_fixture
export STUB_MODE=done
status="$(run_loop)"
check "a DONE handoff stops the loop with success" 0 "$status"
grep -q "the work is complete" "$ROOT/out.txt"
check "the completion is reported" 0 $?
case "$(cat "$ROOT/out.txt")" in *"changed nothing"*) ok=1 ;; *) ok=0 ;; esac
check "a finished project is not reported as a failure to commit" 0 "$ok"
check "the finished work is kept" 2 "$(git -C "$REPO" rev-list --count HEAD)"
check "a spent handoff is not left behind" 1 "$([ -e "$REPO/HANDOFF.md" ]; echo $?)"
drop_fixture

# --- the handoff a blocked run leaves is the message a person has to read, so
#     it stays. Only the clean finish removes it: there the file is a spent
#     worker prompt, and a later session that reads it acts on a run that ended.
new_fixture
export STUB_MODE=blocked
status="$(run_loop)"
check "a blocked handoff exits 0 and stays put" 0 "$status"
check "the blocked handoff is kept for the person" 0 "$([ -e "$REPO/HANDOFF.md" ]; echo $?)"
drop_fixture

# --- a session that commits nothing must not be run again ---
new_fixture
export STUB_MODE=nothing
status="$(run_loop)"
check "no-progress session exits 1" 1 "$status"
grep -q "changed nothing" "$ROOT/out.txt"
check "no-progress reason is reported" 0 $?
drop_fixture

# --- a session whose only work is moving a card on the board made progress,
#     even though the board lives outside the git tree. The next session runs,
#     and the reviewer does not, because there is no new commit to read. A
#     session after it that changes neither the tree nor the board stops the
#     run as before.
new_fixture
export STUB_MODE=statusonly
status="$(run_loop)"
check "a card moved with no commit, then a session that changed nothing, exits 1" 1 "$status"
check "the session after the card moved still ran, and the one after that did not" 2 \
  "$(cat "$STUB_COUNT_FILE")"
grep -q "changed nothing" "$ROOT/out.txt"
check "the session that changed nothing is reported" 0 $?
check "no reviewer ran on a session with no commit" no \
  "$([ -e "$STUB_EVAL_COUNT_FILE" ] && echo yes || echo no)"
drop_fixture

# --- a session whose only work is a finding written into the handoff made
#     progress: the next session reads the finding and fixes it. Measured: a
#     worker that ran out of room to fix a review finding recorded it and
#     handed off, and the driver halted the run on "changed nothing".
new_fixture
export STUB_MODE=handoffthencommit
status="$(run_loop)"
check "a finding recorded in the handoff, then fixed, finishes the run" 0 "$status"
check "the session after the handoff-only one ran" 2 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

# --- but two handoff-only sessions in a row stop the run, so sessions that
#     only rewrite the handoff cannot spin it forever ---
new_fixture
export STUB_MODE=handoffonly
status="$(run_loop)"
check "two handoff-only sessions in a row exit 1" 1 "$status"
check "the second handoff-only session is the last one run" 2 "$(cat "$STUB_COUNT_FILE")"
grep -q "two sessions in a row committed nothing and only rewrote the handoff" "$ROOT/out.txt"
check "the run that only rewrote the handoff twice is reported as such" 0 $?
grep -q "changed nothing" "$ROOT/out.txt"
check "the run that rewrote the handoff is not reported as changing nothing" 1 $?
drop_fixture

new_fixture
export STUB_MODE=handoffthendone
status="$(run_loop)"
check "a clean pass that commits nothing and ends in DONE finishes the run" 0 "$status"
check "the run stops after the session that said DONE" 2 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

new_fixture
export STUB_MODE=tickonly
status="$(run_loop)"
check "sessions that each tick another handoff checklist line do not stop the run" 0 "$status"
check "every session of the ticking run ran" 4 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

# --- a rewritten handoff is not progress when the session left its work
#     uncommitted: that work needs a person, even under a DONE handoff ---
new_fixture
export STUB_MODE=handoffdirty
status="$(run_loop)"
check "a handoff rewritten over uncommitted work exits 1" 1 "$status"
check "no session runs after the one that left work uncommitted" 1 "$(cat "$STUB_COUNT_FILE")"
grep -q "unsaved.txt" "$ROOT/out.txt"
check "the uncommitted file is reported" 0 $?
check "the handoff over uncommitted work is kept" 0 "$([ -e "$REPO/HANDOFF.md" ]; echo $?)"
drop_fixture

new_fixture
export STUB_MODE=handoffcommithandoff
status="$(run_loop)"
check "handoff-only sessions with a commit between them do not stop the run" 0 "$status"
check "every session of that run ran" 4 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

new_fixture
export STUB_MODE=handoffboardhandoff
status="$(run_loop)"
check "handoff-only sessions with a card move between them do not stop the run" 0 "$status"
check "every session of the run with a card move ran" 4 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

# --- a session walking a demo commits nothing and moves no card, so the step it
#     adds to the walk record named on the handoff's WALK: line is its progress.
#     The record is gitignored, like the handoff. ---
new_walk_fixture() {
  new_fixture
  echo "/.plans/" >> "$REPO/.git/info/exclude"
  mkdir -p "$REPO/.plans/walk"
  : > "$REPO/.plans/walk/record.txt"
  local walk=.plans/walk/record.txt
  [ "${1:-}" = absolute ] && walk="$REPO/$walk"
  printf 'Continue the walk.\nWALK: %s\n' "$walk" > "$REPO/HANDOFF.md"
}

new_walk_fixture
export STUB_MODE=walkonly
status="$(run_loop)"
check "walk sessions that each add a step to the walk record do not stop the run" 0 "$status"
check "every walk session ran" 4 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

new_walk_fixture absolute
export STUB_MODE=walkonly
export STUB_WALK="$REPO/.plans/walk/record.txt"
status="$(run_loop)"
check "a walk record named by an absolute path counts its steps as progress" 0 "$status"
check "every walk session with an absolute record path ran" 4 "$(cat "$STUB_COUNT_FILE")"
unset STUB_WALK
drop_fixture

new_walk_fixture
rm "$REPO/.plans/walk/record.txt"
export STUB_MODE=walkonly
status="$(run_loop)"
check "a walk record that does not exist yet does not stop the run" 0 "$status"
check "every walk session ran after the record was created" 4 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

new_walk_fixture
export STUB_MODE=walkstalled
status="$(run_loop)"
check "walk sessions that add no step stop after two handoff rewrites" 1 "$status"
check "the second stalled walk session is the last one run" 2 "$(cat "$STUB_COUNT_FILE")"
grep -q "two sessions in a row committed nothing and only rewrote the handoff" "$ROOT/out.txt"
check "the stalled walk is reported as handoff rewrites" 0 $?
drop_fixture

new_walk_fixture
export STUB_MODE=walkswitch
status="$(run_loop)"
check "naming a new walk record each session is not progress" 1 "$status"
check "the second session naming a new walk record is the last one run" 2 "$(cat "$STUB_COUNT_FILE")"
drop_fixture

# --- a session that rewrites the last commit without changing the code must not
#     be run again either. A session may now amend the unfinished commit its
#     predecessor left, so HEAD moving no longer proves that anything happened:
#     measured, an amend that touches no file still produces a new commit id as
#     soon as it lands in a later second than the commit it replaces. The tree
#     hash is what distinguishes work from a rewrite, so that is what the driver
#     compares.
new_fixture
export STUB_MODE=amendonly
status="$(run_loop)"
check "a session that amended without changing the code exits 1" 1 "$status"
grep -q "changed nothing" "$ROOT/out.txt"
check "the no-progress reason is reported for an amend that changed no code" 0 $?
# The one that bites. Watching HEAD, the driver reads each rewrite as progress
# and launches another session, so it takes a second iteration to notice — and
# only because this stub happens to repeat itself. Watching the tree, it stops
# on the first.
case "$(cat "$ROOT/out.txt")" in *"iteration 2"*) ok=1 ;; *) ok=0 ;; esac
check "the rewrite is caught on the first iteration, not the second" 0 "$ok"
drop_fixture

# --- a session whose work lands in a second repository is progress when that
#     repository is watched. A session building a library the app installs
#     commits there and leaves the app's tree alone; read from the app alone,
#     that looks like a session that changed nothing.
new_fixture
new_other_repo
mkdir "$ROOT/idle"
git -C "$ROOT/idle" init -q
git -C "$ROOT/idle" -c user.email=test@example.com -c user.name=Test \
  commit -q --allow-empty -m "initial"
export STUB_MODE=otherrepo
status="$(run_loop --logs "$ROOT/logs" --also-watch "$STUB_OTHER_REPO" --also-watch "$ROOT/idle")"
check "a commit only in a watched repository is progress" 0 "$status"
check "the session after it runs" 2 "$(cat "$STUB_COUNT_FILE")"
OTHER_BEFORE="$(git -C "$STUB_OTHER_REPO" rev-parse HEAD~1)"
case "$(cat "$STUB_EVAL_PROMPT_FILE")" in
  *"git -C $(printf %q "$STUB_OTHER_REPO") diff $OTHER_BEFORE..HEAD"*) ok=0 ;; *) ok=1 ;;
esac
check "the reviewer is told how to reach the watched repository's diff" 0 "$ok"
case "$(cat "$STUB_EVAL_PROMPT_FILE")" in *"$ROOT/idle"*) ok=1 ;; *) ok=0 ;; esac
check "a watched repository the session left alone is not put to the reviewer" 0 "$ok"
check "the watched repository's commit counts in the iteration record" 1 \
  "$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["commits"])' \
    "$(find "$ROOT/logs" -name 'iter-*-1.json' | head -1)")"
drop_fixture

# --- work left uncommitted in a watched repository stops the loop the way it
#     does in the main one, and the stop names the repository it is in ---
new_fixture
new_other_repo
export STUB_MODE=otherrepo STUB_OTHER_DIRT=1
check "uncommitted work in a watched repository exits 1" 1 \
  "$(run_loop --also-watch "$STUB_OTHER_REPO")"
check "no session runs after it" 1 "$(cat "$STUB_COUNT_FILE")"
case "$(cat "$ROOT/out.txt")" in *"$STUB_OTHER_REPO:"$'\n'"?? half.txt"*) ok=0 ;; *) ok=1 ;; esac
check "the stop names the watched repository and its uncommitted file" 0 "$ok"
unset STUB_OTHER_DIRT
drop_fixture

# --- an amend in a watched repository that changes no file is no progress, for
#     the same reason as the amend above: its commit id moves, its tree does not.
new_fixture
new_other_repo
export STUB_MODE=amendonly STUB_AMEND_REPO="$STUB_OTHER_REPO"
check "a session that only amended a watched repository exits 1" 1 \
  "$(run_loop --also-watch "$STUB_OTHER_REPO")"
case "$(cat "$ROOT/out.txt")" in *"iteration 2"*) ok=1 ;; *) ok=0 ;; esac
check "the watched rewrite is caught on the first iteration" 0 "$ok"
unset STUB_AMEND_REPO
drop_fixture

# --- a watched directory that is not a repository is refused before any
#     session runs, because its tree could never be read to count progress ---
new_fixture
mkdir "$ROOT/plain"
check "watching a directory outside git exits 1" 1 "$(run_loop --also-watch "$ROOT/plain")"
check "no session ran against an unwatchable directory" no \
  "$([ -e "$STUB_PROMPT_FILE" ] && echo yes || echo no)"
grep -q "not a git repository: $ROOT/plain" "$ROOT/out.txt"
check "the directory that is not a repository is named" 0 $?
check "watching a missing directory exits 1" 1 "$(run_loop --also-watch "$ROOT/gone")"
grep -q "no such directory: $ROOT/gone" "$ROOT/out.txt"
check "the missing directory is named" 0 $?
# A repository with no commit has no tree to compare, so git would stop the
# run partway through its first iteration with a message of its own.
git -C "$ROOT/plain" init -q
check "watching a repository with no commit exits 1" 1 "$(run_loop --also-watch "$ROOT/plain")"
grep -q "no commit yet in $ROOT/plain" "$ROOT/out.txt"
check "the repository with no commit is named" 0 $?
check "no session ran against a repository with no commit" no \
  "$([ -e "$STUB_PROMPT_FILE" ] && echo yes || echo no)"
echo "Continue the work." > "$ROOT/plain/HANDOFF.md"
check "a main repository with no commit exits 1" 1 \
  "$( ( cd "$ROOT/plain" && "$LOOP" "$ROOT/plain" ) > "$ROOT/out.txt" 2>&1; echo $?)"
grep -q "no commit yet in $ROOT/plain" "$ROOT/out.txt"
check "the main repository with no commit is named" 0 $?
drop_fixture

# --- a session that raises a question with nothing to commit is blocked, not
#     stalled. The handoff is gitignored, so writing BLOCKED moves no tree, and a
#     driver that compares trees before it reads the handoff calls the question
#     "changed nothing" and exits 1. Measured on the first launch of a real run.
new_fixture
export STUB_MODE=blockednocommit
status="$(run_loop)"
check "blocking with nothing to commit exits 0" 0 "$status"
grep -q "stopping: the handoff is blocked" "$ROOT/out.txt"
check "blocking with nothing to commit is reported as blocked" 0 $?
grep -q "changed nothing" "$ROOT/out.txt"
check "blocking with nothing to commit is not reported as a stall" 1 $?
drop_fixture

# --- a question raised with the work left uncommitted is still printed, and the
#     uncommitted work is named beside it, because both need a person ---
new_fixture
export STUB_MODE=blockeddirty
status="$(run_loop)"
check "blocking with work left uncommitted exits 1" 1 "$status"
grep -q "pick a colour" "$ROOT/out.txt"
check "the operator's question is printed" 0 $?
grep -q "left work uncommitted" "$ROOT/out.txt"
check "the uncommitted work is reported beside the question" 0 $?
drop_fixture

new_fixture
new_other_repo
export STUB_MODE=blockeddirty STUB_DIRT_REPO="$STUB_OTHER_REPO"
check "blocking with work left uncommitted in a watched repository exits 1" 1 \
  "$(run_loop --also-watch "$STUB_OTHER_REPO")"
case "$(cat "$ROOT/out.txt")" in *"left work uncommitted"*"$STUB_OTHER_REPO"*) ok=0 ;; *) ok=1 ;; esac
check "the watched repository's uncommitted work is named beside the question" 0 "$ok"
unset STUB_DIRT_REPO
drop_fixture

# --- a blocked stop names the findings nobody has acted on yet ---
#
# The reviewer reads the blocking session's last commit, and the next session
# that would have been handed its findings never runs. Without the path printed
# here, the findings sit unread in the logs directory.
new_fixture
export STUB_MODE=runs
export STUB_RUNS=1
export STUB_ANSWER="FAIL
- file.txt:1 — the widget count is off by one"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a blocked stop with findings pending exits 0" 0 "$status"
FINDINGS_NAME="$(basename "$(ls "$ROOT/logs"/findings-*.md 2>/dev/null | tail -n 1)")"
# Read after the stop line only: the path is also printed when the reviewer
# first reports, which says nothing about whether the stop names it.
STOP_TEXT="$(sed -n '/stopping: the handoff is blocked/,$p' "$ROOT/out.txt")"
case "$STOP_TEXT" in *"$FINDINGS_NAME"*) ok=0 ;; *) ok=1 ;; esac
check "a blocked stop names the findings file still pending" 0 "$ok"
unset STUB_RUNS STUB_ANSWER
drop_fixture

# The same, when the blocking session had nothing to commit: the findings are
# the previous session's, still pending.
new_fixture
export STUB_MODE=committhenblock
export STUB_ANSWER="FAIL
- file.txt:1 — the widget count is off by one"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a blocked stop with nothing committed and findings pending exits 0" 0 "$status"
FINDINGS_NAME="$(basename "$(ls "$ROOT/logs"/findings-*.md 2>/dev/null | tail -n 1)")"
# Read after the stop line only: the path is also printed when the reviewer
# first reports, which says nothing about whether the stop names it.
STOP_TEXT="$(sed -n '/stopping: the handoff is blocked/,$p' "$ROOT/out.txt")"
case "$STOP_TEXT" in *"$FINDINGS_NAME"*) ok=0 ;; *) ok=1 ;; esac
check "a blocked stop with nothing committed names the pending findings file" 0 "$ok"
unset STUB_ANSWER
drop_fixture

# --- a blocked handoff with the reviewer's findings unfixed goes back for one
#     more session, the way DONE does, and stops once nothing is pending ---
#
# Measured on one project's S3 run: a session committed five times, then wrote
# BLOCKED, and the reviewer found a test that could not fail in its last
# commit. The driver stopped on the question with the finding unread, so the
# operator got a demo request on top of a known weak test.
new_fixture
export STUB_MODE=blocked
export STUB_ANSWER_FIRST="FAIL
- file.txt:1 — the widget count is off by one"
export STUB_ANSWER=PASS
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a blocked handoff with findings pending is sent back, then stops with success" 0 "$status"
check "the blocked handoff got one more session to fix the findings" 3 "$(git -C "$REPO" rev-list --count HEAD)"
grep -q "widget count is off by one" "$ROOT/last-prompt.txt"
check "the session sent back is handed the findings" 0 $?
grep -q "keep its BLOCKED line" "$ROOT/last-prompt.txt"
check "the session sent back is told to keep the question for the operator" 0 $?
grep -q "Sending it back rather than stopping (1 of 2)" "$ROOT/out.txt"
check "the send-back is reported with its count" 0 $?
unset STUB_ANSWER_FIRST STUB_ANSWER
drop_fixture

# A session that keeps blocking while the reviewer keeps finding something gets
# two more tries, then the run stops on the question for a person.
new_fixture
export STUB_MODE=blocked
export STUB_ANSWER="FAIL
- file.txt:1 — the widget count is off by one"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a blocked handoff the reviewer never clears still stops on the question" 0 "$status"
check "a blocked handoff is sent back at most twice" 4 "$(git -C "$REPO" rev-list --count HEAD)"
grep -q "stopping: the handoff is blocked" "$ROOT/out.txt"
check "the final stop is reported as blocked" 0 $?
unset STUB_ANSWER
drop_fixture

# The same, with each review naming a different file, so the same-file bound
# never fires and only the bound on blocked send-backs can stop the run. The
# stub commits five times at most; past that, a run with no such bound ends on
# a session that changed nothing, three commits later than this one.
new_fixture
export STUB_MODE=blocked
export STUB_BLOCKED_COMMITS=5
export STUB_ANSWER="FAIL
- file@N@.txt:1 — the widget count is off by one"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a blocked handoff over findings in new files each time still stops on the question" 0 "$status"
check "the bound on blocked send-backs holds when each finding names a new file" 4 \
  "$(git -C "$REPO" rev-list --count HEAD)"
grep -q "stopping: the handoff is blocked" "$ROOT/out.txt"
check "the run stops on the question once the bound is reached" 0 $?
unset STUB_BLOCKED_COMMITS STUB_ANSWER
drop_fixture

# A blocked handoff over a dirty tree is not sent back, even with findings
# pending: the stop has to print the question beside the uncommitted work, and
# a session sent back would reach the dirty-tree stop, which prints neither.
new_fixture
export STUB_MODE=blockedcommitdirty
export STUB_ANSWER="FAIL
- file.txt:1 — the widget count is off by one"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a blocked handoff over a dirty tree with findings pending exits 1" 1 "$status"
grep -q "Sending it back" "$ROOT/out.txt"
check "a blocked handoff over a dirty tree is not sent back" 1 $?
grep -q "pick a colour" "$ROOT/out.txt"
check "the question is printed beside the dirty tree" 0 $?
grep -q "left work uncommitted" "$ROOT/out.txt"
check "the uncommitted work is named beside the question" 0 $?
unset STUB_ANSWER
drop_fixture

new_fixture
new_other_repo
export STUB_MODE=blockedcommitdirty STUB_DIRT_REPO="$STUB_OTHER_REPO"
export STUB_ANSWER="FAIL
- file.txt:1 — the widget count is off by one"
mkdir -p "$ROOT/logs"
run_loop --logs "$ROOT/logs" --also-watch "$STUB_OTHER_REPO" >/dev/null
grep -q "Sending it back" "$ROOT/out.txt"
check "a blocked handoff over a dirty watched repository is not sent back" 1 $?
unset STUB_ANSWER STUB_DIRT_REPO
drop_fixture

# --- work left half-applied stops the loop before it starts another session ---
new_fixture
export STUB_MODE=dirty
status="$(run_loop)"
check "dirty tree exits 1" 1 "$status"
grep -q "left work uncommitted" "$ROOT/out.txt"
check "dirty tree reason is reported" 0 $?
drop_fixture

new_fixture
new_other_repo
export STUB_MODE=dirty STUB_DIRT_REPO="$STUB_OTHER_REPO"
run_loop --also-watch "$STUB_OTHER_REPO" >/dev/null
case "$(cat "$ROOT/out.txt")" in *"left work uncommitted"*"$STUB_OTHER_REPO"*) ok=0 ;; *) ok=1 ;; esac
check "work left half-applied in a watched repository is reported" 0 "$ok"
unset STUB_DIRT_REPO
drop_fixture

# --- denied tools are surfaced; a session that could not run its build still
#     reports success, so the count is the only way anyone finds out ---
new_fixture
export STUB_MODE=denied
status="$(run_loop)"
check "a session with denied tools still counts as progress" 0 "$status"
grep -q "3 tool call(s) were denied" "$ROOT/out.txt"
check "the denial count is reported" 0 $?
grep -q "Bash x2" "$ROOT/out.txt"
check "denials are broken down by tool" 0 $?
drop_fixture

# --- a session that did not finish stops the loop even though it committed
#     and even though claude exited 0 ---
new_fixture
export STUB_MODE=cutoff
status="$(run_loop)"
check "a session that did not finish stops the loop" 1 "$status"
check "it does not start another session" 2 "$(git -C "$REPO" rev-list --count HEAD)"
grep -q "did not finish" "$ROOT/out.txt"
check "the cutoff is reported" 0 $?
grep -q "max_turns" "$ROOT/out.txt"
check "the reason it stopped is named" 0 $?
drop_fixture

# --- a session that empties or mangles the handoff stops the loop, rather than
#     handing the next one no task at all ---
new_fixture
export STUB_MODE=emptyhandoff
status="$(run_loop)"
check "an emptied handoff stops the loop" 1 "$status"
check "the next session never started" 2 "$(git -C "$REPO" rev-list --count HEAD)"
grep -q "handoff file is missing or empty" "$ROOT/out.txt"
check "the emptied handoff is reported" 0 $?
drop_fixture

# --- a session that reports an error stops the loop ---
new_fixture
export STUB_MODE=errored
status="$(run_loop)"
check "an errored session stops the loop" 1 "$status"
grep -q "reported an error" "$ROOT/out.txt"
check "the error is reported" 0 $?
drop_fixture

# --- a usage limit is waited out and the iteration tried once more, rather
#     than stopping on "claude exited 1" with the reset time sitting unread in
#     the run JSON ---
#
# Measured on 2026-09-12/13: the driver stopped at 21:17 on a limit that reset
# at 22:20, and nobody relaunched until 23:16. One hour was the limit; the
# second hour was the stop. Twenty-seven run and eval records in that
# project's logs carry api_error_status 429 with "resets <time> (<zone>)" in the result.
new_fixture
export STUB_MODE=limitonce
status="$(run_loop)"
check "a session that hit the limit is tried again after the reset" 0 "$status"
check "the retry did the work" 2 "$(git -C "$REPO" rev-list --count HEAD)"
check "claude was called twice for the one iteration" 2 "$(cat "$STUB_COUNT_FILE")"
check "the driver slept once" 1 "$(wc -l < "$STUB_SLEEP_FILE" | tr -d ' ')"
SLEPT="$(cat "$STUB_SLEEP_FILE")"
# Two hours to the reset, a minute of margin past it, and the seconds the
# clock moved between the fixture writing the time and the driver reading it.
check "and slept until the reset, not a fixed interval" 1 \
  "$([ "$SLEPT" -ge 7140 ] && [ "$SLEPT" -le 7320 ] && echo 1 || echo "0 ($SLEPT)")"
grep -q "the session hit the usage limit" "$ROOT/out.txt"
check "the wait is reported" 0 $?
drop_fixture

# --- a reset time a few minutes gone is a limit that has just lifted: the retry
#     is immediate, not tomorrow ---
new_fixture
export STUB_MODE=limitonce
export STUB_RESET_AT="$(python3 -c '
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo
t = datetime.now(ZoneInfo("America/Chicago")) - timedelta(minutes=3)
print(t.strftime("%I:%M%p").lstrip("0").lower())
')"
status="$(run_loop)"
check "a limit whose reset has just passed is tried again at once" 0 "$status"
check "after the margin alone" 60 "$(cat "$STUB_SLEEP_FILE")"
drop_fixture

# --- but only once: a limit that is still there after the wait stops the run ---
new_fixture
export STUB_MODE=limitalways
status="$(run_loop)"
check "a limit hit again after the wait stops the loop" 1 "$status"
check "the iteration was tried exactly twice" 2 "$(cat "$STUB_COUNT_FILE")"
check "the driver slept only once" 1 "$(wc -l < "$STUB_SLEEP_FILE" | tr -d ' ')"
grep -q "stopping: the session hit the usage limit again" "$ROOT/out.txt"
check "the second limit is reported as the stop" 0 $?
drop_fixture

# --- a reset time this cannot read stops the run and shows the limit's own
#     words, so the person relaunching knows when ---
new_fixture
export STUB_MODE=limitunreadable
status="$(run_loop)"
check "an unreadable reset time stops the loop" 1 "$status"
check "without sleeping" 0 "$(cat "$STUB_SLEEP_FILE" 2>/dev/null | wc -l | tr -d ' ')"
grep -q "stopping: the session hit the usage limit" "$ROOT/out.txt"
check "the limit is reported as the stop" 0 $?
grep -q "resets when it resets" "$ROOT/out.txt"
check "in the limit's own words" 0 $?
drop_fixture

# --- the reviewer hitting the limit gets the same wait, so the next session is
#     not started into a wall ---
new_fixture
export STUB_MODE=blocked
export STUB_EVAL_LIMIT_FIRST=1
status="$(run_loop)"
unset STUB_EVAL_LIMIT_FIRST
check "the loop still exits cleanly when the reviewer hit the limit" 0 "$status"
check "the review was tried again after the reset" 2 "$(cat "$STUB_EVAL_COUNT_FILE")"
check "the driver slept once for the reviewer" 1 "$(wc -l < "$STUB_SLEEP_FILE" | tr -d ' ')"
grep -q "the reviewer hit the usage limit" "$ROOT/out.txt"
check "the reviewer's wait is reported" 0 $?
drop_fixture

# --- an unreadable summary is not treated as success ---
new_fixture
export STUB_MODE=garbage
status="$(run_loop)"
check "an unreadable summary does not stop the loop on its own" 0 "$status"
grep -q "could not read the run summary" "$ROOT/out.txt"
check "the unreadable summary is reported" 0 $?
drop_fixture

# --- a crashed session propagates its exit code ---
new_fixture
export STUB_MODE=crash
status="$(run_loop)"
check "crashed session propagates exit code" 3 "$status"
drop_fixture

# --- a dirty tree at the very start is refused before any session runs ---
new_fixture
echo "uncommitted" >> "$REPO/file.txt"
export STUB_MODE=commit
status="$(run_loop)"
check "pre-existing dirt is refused" 1 "$status"
check "nothing was committed" 1 "$(git -C "$REPO" rev-list --count HEAD)"
drop_fixture

# --- what the child session is actually handed: the handoff, then the contract ---
new_fixture
export STUB_MODE=blocked
printf 'DO THE NEXT THING.\n' > "$REPO/HANDOFF.md"
git -C "$REPO" add -A && git -C "$REPO" commit -qm "handoff"
status="$(run_loop)"
check "one session ran and then blocked" 0 "$status"
case "$(cat "$ROOT/out.txt")" in *'$'*) ok=1 ;; *) ok=0 ;; esac
check "the driver reports no dollar figure" 0 "$ok"
drop_fixture

# --- the ceiling is enforced by the operator's own hook, not a second one ---
#
# A PostToolUse hook reads a session's own transcript on every tool call, so the
# ceiling holds even when the session never reaches one of the three points the
# contract names. That hook belongs to the operator's settings.json, where it
# fires in every session on the machine. A driver registering a second one would
# make every tool call inside a worker run the same check twice.
new_fixture
export STUB_MODE=blocked
status="$(run_loop --logs "$ROOT/logs")"
check "a run completes with no settings file of the driver's own" 0 "$status"
check "the driver writes no hook-settings.json into the logs" 0 \
  "$([ -e "$ROOT/logs/hook-settings.json" ] && echo 1 || echo 0)"
drop_fixture

# --- the driver runs from a path with a space and a quote in it ---
#
# A directory name carrying a space and a double quote at once is the cheapest
# way to catch a path the script interpolates without quoting it. The driver
# writes its own script directory into the protocol it hands each session, and
# that protocol reaches the session as one shell argument.
new_fixture
ODD="$ROOT/od d\"ir"
mkdir -p "$ODD"
cp "$HERE/run-loop.sh" "$HERE/session_budget.py" "$ODD/"
export STUB_MODE=blocked
( cd "$REPO" && bash "$ODD/run-loop.sh" "$REPO" --logs "$ROOT/logs2" ) > "$ROOT/odd.txt" 2>&1
check "the driver runs from a path with a space and a quote in it" 0 "$?"
drop_fixture

# --- guards that stop the loop before it can spend anything ---
new_fixture
status="$( ( "$LOOP" "$ROOT" ) >/dev/null 2>&1; echo $? )"
check "a non-repo directory is refused" 1 "$status"
rm "$REPO/HANDOFF.md"
status="$(run_loop)"
check "a missing handoff is refused" 1 "$status"
drop_fixture

# --- values that are not values are refused before any session runs ---
new_fixture
export STUB_MODE=commit
status="$(run_loop --handoff-at "0') or __import__('os').system('touch $ROOT/PWNED') or float('0")"
check "a threshold that is not a number is refused" 1 "$status"
check "nothing was executed through the threshold" 1 "$([ -e "$ROOT/PWNED" ] && echo 0 || echo 1)"
check "no session ran" 1 "$(git -C "$REPO" rev-list --count HEAD)"
status="$(run_loop --handoff-at "; rm -rf /")"
check "a threshold that is a shell fragment is refused" 1 "$status"
status="$(run_loop --handoff-at)"
check "an option with no value is refused" 1 "$status"
# The count is gone and the money flags never existed: none may be quietly
# accepted and ignored. Each must be refused as an unknown option.
for gone in --budget-usd --ceiling-usd --iterations; do
  status="$(run_loop "$gone" 100)"
  check "$gone is refused rather than ignored" 1 "$status"
done
drop_fixture

# --- a logs directory inside the repo would read as unfinished work ---
new_fixture
export STUB_MODE=blocked
status="$(run_loop --logs "$REPO")"
check "logs in the repo root are refused" 1 "$status"
status="$(run_loop --logs "$REPO/logs")"
check "logs in a repo subdirectory are refused" 1 "$status"
printf 'logs/\n' > "$REPO/.gitignore"
git -C "$REPO" add -A && git -C "$REPO" commit -qm "ignore logs"
status="$(run_loop --logs "$REPO/logs")"
check "logs in an ignored subdirectory are allowed" 0 "$status"
drop_fixture

# --- the default logs directory is private; a named one is left alone ---
new_fixture
export STUB_MODE=blocked
status="$(run_loop)"
check "the default logs directory works" 0 "$status"
check "the default logs directory is owner-only" 700 \
  "$(stat -c '%a' "$ROOT/home/.claude/session-loop/repo" 2>/dev/null || stat -f '%Lp' "$ROOT/home/.claude/session-loop/repo")"
check "its parent is owner-only too" 700 \
  "$(stat -c '%a' "$ROOT/home/.claude/session-loop" 2>/dev/null || stat -f '%Lp' "$ROOT/home/.claude/session-loop")"
drop_fixture

new_fixture
export STUB_MODE=blocked
mkdir -p "$ROOT/mylogs"; chmod 755 "$ROOT/mylogs"
status="$(run_loop --logs "$ROOT/mylogs")"
check "a named logs directory still works" 0 "$status"
check "a named logs directory keeps its permissions" 755 "$(stat -c '%a' "$ROOT/mylogs" 2>/dev/null || stat -f '%Lp' "$ROOT/mylogs")"
check "a run summary was written there" 1 "$(ls "$ROOT/mylogs"/run-*.json 2>/dev/null | wc -l | tr -d ' ')"
drop_fixture

# --- dry run shows the command and spends nothing ---
new_fixture
export STUB_MODE=commit
status="$(run_loop --dry-run)"
check "dry run exits 0" 0 "$status"
check "dry run commits nothing" 1 "$(git -C "$REPO" rev-list --count HEAD)"
grep '^would run:' "$ROOT/out.txt" | grep -q '^would run: ENABLE_CLAUDEAI_MCP_SERVERS=false claude -p <.*--disallowed-tools Artifact'
check "dry run shows the connectors and Artifact turned off" 0 $?
drop_fixture

# --- a second session reviews each iteration ---
new_fixture
export STUB_MODE=blocked
status="$(run_loop)"
check "the loop still exits cleanly with an evaluator in it" 0 "$status"
check "the evaluator ran once for the one iteration" 1 "$(cat "$STUB_EVAL_COUNT_FILE" 2>/dev/null || echo 0)"
drop_fixture

# --- what the evaluator found reaches the session that can act on it ---
#
# An answer nobody reads is worth nothing. On FAIL the findings go in front of
# the next builder's handoff, rather than into a file in the repository: writing
# them into the tree would leave it dirty, and the driver's own dirty-tree gate
# would then halt the run on the evidence it just produced.
new_fixture
export STUB_MODE=runs
export STUB_RUNS=3
export STUB_ANSWER="FAIL
- file.txt:1 — the widget count is off by one"
# A logs directory inside the fixture, not the shared default: the default is
# not cleaned between fixtures, so a findings file left by an earlier scenario
# would make this pass whether or not this run wrote one.
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a failing answer does not by itself stop the run" 0 "$status"
NEXT_PROMPT="$(tr '\n' ' ' < "$STUB_PROMPT_FILE" | tr -s ' ')"
case "$NEXT_PROMPT" in *"the widget count is off by one"*) ok=0 ;; *) ok=1 ;; esac
check "the next session is handed what the evaluator found" 0 "$ok"
case "$NEXT_PROMPT" in *"Continue the work"*) ok=0 ;; *) ok=1 ;; esac
check "the handoff still reaches it too" 0 "$ok"
check "the findings are kept where the operator can read them" 1 \
  "$([ -n "$(ls "$ROOT/logs"/findings-*.md 2>/dev/null)" ] && echo 1 || echo 0)"
drop_fixture

# --- a clean answer adds nothing to the next prompt ---
new_fixture
export STUB_MODE=runs
export STUB_RUNS=3
export STUB_ANSWER="PASS"
status="$(run_loop)"
check "a clean run still finishes" 0 "$status"
NEXT_PROMPT="$(cat "$STUB_PROMPT_FILE")"
case "$NEXT_PROMPT" in *"found the following"*) ok=1 ;; *) ok=0 ;; esac
check "a passing answer puts no findings block in the next prompt" 0 "$ok"
drop_fixture

# --- a reviewer that clears its throat first has still answered ---
#
# Measured in a real run: the evaluator wrote "No callers exist yet. I can reason
# about the slice arithmetic directly without needing to execute it." and then
# FAIL and its finding. Reading only the first line called that unclear and
# handed the next session the preamble as though it were a finding.
new_fixture
export STUB_MODE=blocked
# The preamble names an answer word on purpose. Scanning for PASS or FAIL as a
# substring rather than as the whole line reads this first sentence as the
# answer, and the run then has an answer it cannot act on at all.
export STUB_ANSWER="I checked whether the existing tests PASS, and they do.

FAIL
- util.py:3 — take() returns size + 1 items, not size"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "an answer behind a preamble still runs cleanly" 0 "$status"
FOUND="$(cat "$ROOT/logs"/findings-*.md 2>/dev/null)"
case "$FOUND" in *"take() returns size + 1 items"*) ok=0 ;; *) ok=1 ;; esac
check "the finding behind a preamble is kept" 0 "$ok"
case "$FOUND" in *"I checked whether"*) ok=1 ;; *) ok=0 ;; esac
check "the preamble is not passed on as a finding" 0 "$ok"
# What the driver says it did is the discriminating check. Read the answer as a
# substring and the preamble sentence becomes the answer — a value no branch
# below matches, so the run reports it could not read the reviewer at all and
# the findings reach nobody, while the findings file still looks correct.
case "$(cat "$ROOT/out.txt")" in
  *"the reviewer found something"*) ok=0 ;;
  *) ok=1 ;;
esac
check "the run reports a finding rather than an unreadable answer" 0 "$ok"
drop_fixture

# --- a line about a failing test is not mistaken for the answer ---
new_fixture
export STUB_MODE=blocked
export STUB_ANSWER="FAIL
- t.py:9 — the test named for a FAIL case asserts PASS instead"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a finding mentioning the answer words still runs" 0 "$status"
case "$(cat "$ROOT/logs"/findings-*.md 2>/dev/null)" in
  *"the test named for a FAIL case asserts PASS instead"*) ok=0 ;; *) ok=1 ;; esac
check "a finding that mentions PASS and FAIL survives intact" 0 "$ok"
drop_fixture

# --- findings stop being sent once they stop being found ---
#
# Without this the block is set on a failing iteration and never cleared, so
# every later session is handed findings about a commit somebody already fixed
# and told to deal with them first. It re-reads the diff, finds them gone, and
# the loop pays for that on every remaining iteration. A run that fails once and
# then passes is the only shape that shows it, which is why the stub can vary
# its answer at all.
new_fixture
export STUB_MODE=runs
export STUB_RUNS=3
export STUB_ANSWER_FIRST="FAIL
- file.txt:1 — a stale finding that gets fixed straight away"
export STUB_ANSWER="PASS"
status="$(run_loop)"
check "a run that fails once then passes still finishes" 0 "$status"
case "$(cat "$STUB_PROMPT_FILE")" in
  *"a stale finding that gets fixed straight away"*) ok=1 ;;
  *) ok=0 ;;
esac
check "findings are not repeated to sessions after they stop being found" 0 "$ok"
unset STUB_ANSWER_FIRST
drop_fixture

# --- "finished" is not the last word while the reviewer is still holding
#     something ---
#
# The loop used to take DONE off the handoff's first line and stop there and
# then, which is the one moment the reviewer's findings can be about the commit
# nobody will ever look at again. A session declares the work complete, the
# reviewer reads that final commit, finds something, and the run exits reporting
# success with the findings still in the logs directory unread. This is the gap
# the research is loudest about: the thing that ends the loop should be a check
# the agent does not get to make about its own work.
new_fixture
export STUB_MODE=donethenfix
export STUB_ANSWER_FIRST="FAIL
- file.txt:1 — the last commit left the counter off by one"
export STUB_ANSWER="PASS"
status="$(run_loop)"
check "a run sent back and then cleared still ends cleanly" 0 "$status"
check "the session that said DONE was asked again" 2 "$(cat "$STUB_COUNT_FILE")"
case "$(cat "$STUB_PROMPT_FILE")" in
  *"the last commit left the counter off by one"*) ok=0 ;; *) ok=1 ;; esac
check "the session sent back is told what was found" 0 "$ok"
case "$(cat "$ROOT/out.txt")" in *"Sending it back rather than stopping"*) ok=0 ;; *) ok=1 ;; esac
check "the run says why it did not stop at DONE" 0 "$ok"
unset STUB_ANSWER_FIRST
drop_fixture

# --- but sending it back cannot go on forever ---
#
# A reviewer that keeps failing a session that keeps declaring victory is a
# standoff, and an unbounded loop resolves it by spending until the account runs
# out. It stops and says a person is needed instead.
new_fixture
export STUB_MODE=alwaysdone
export STUB_ANSWER="FAIL
- file.txt:1 — still wrong"
# Under a wall clock, because the failure this guards against is a loop that
# never ends. Without the timeout a counter that stops advancing does not fail
# this test, it hangs the whole suite — measured, by mutating the increment to
# a no-op and watching the run never come back.
status="$( ( cd "$REPO" && timeout 120 "$LOOP" "$REPO" --eval ) > "$ROOT/out.txt" 2>&1; echo $? )"
check "an endless standoff stops rather than spinning" 1 "$status"
case "$(cat "$ROOT/out.txt")" in *"needs a person"*) ok=0 ;; *) ok=1 ;; esac
check "it says a person has to decide it" 0 "$ok"
drop_fixture

# --- the reviewer runs only when the operator turns it on ---
new_fixture
export STUB_MODE=blocked
status="$( ( cd "$REPO" && "$LOOP" "$REPO" ) > "$ROOT/out.txt" 2>&1; echo $? )"
check "a run with no reviewer option exits cleanly" 0 "$status"
check "a run with no reviewer option runs its session" 1 "$(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0)"
check "a run with no reviewer option runs no evaluator" 0 "$(cat "$STUB_EVAL_COUNT_FILE" 2>/dev/null || echo 0)"
drop_fixture

new_fixture
export STUB_MODE=blocked
export STUB_ANSWER="PASS"
status="$( ( cd "$REPO" && "$LOOP" "$REPO" --eval-model opus ) > "$ROOT/out.txt" 2>&1; echo $? )"
check "--eval-model is accepted" 0 "$status"
case "$(cat "$STUB_EVAL_ARGV_FILE")" in *"--model opus"*) ok=0 ;; *) ok=1 ;; esac
check "--eval-model picks the model the evaluator runs on" 0 "$ok"
drop_fixture

new_fixture
export STUB_MODE=blocked
status="$(run_loop --no-eval)"
check "--no-eval is accepted" 0 "$status"
check "--no-eval means no evaluator ran at all" 0 "$(cat "$STUB_EVAL_COUNT_FILE" 2>/dev/null || echo 0)"
drop_fixture

# --- the model name reaches a command line, so it is checked here ---
#
# Same discipline as --handoff-at: a value that ends up as an argument is
# validated at the door rather than trusted downstream. --model gets the same
# check because it is the same class of value and had none.
new_fixture
export STUB_MODE=blocked
status="$(run_loop --eval-model "sonnet --dangerously-skip-permissions")"
check "an --eval-model carrying another flag is refused" 1 "$status"
status="$(run_loop --eval-model "; rm -rf /")"
check "an --eval-model carrying a shell command is refused" 1 "$status"
status="$(run_loop --model "opus --dangerously-skip-permissions")"
check "a --model carrying another flag is refused" 1 "$status"
drop_fixture

# --- a reviewer and a session stuck on the same file stop rather than spin ---
#
# The reviewer reads one diff cold and reports what it can point at a file and
# line for, so it cannot tell that the file it keeps failing has stopped
# mattering. Each finding it returns becomes the next session's first job, and a
# correct finding is the kind that gets fixed — which puts the same file back in
# front of it. Measured on a real run: three iterations and about ten million
# weighted tokens went into the failure semantics of a one-shot script whose
# only job had finished two iterations earlier. This is MAX_DONE_OVERRIDES for
# the case where nobody claims to be finished.
new_fixture
export STUB_MODE=commit
export STUB_ANSWER="FAIL
- file.txt:1 — the docstring promises what the code does not do"
# Under a wall clock, for the same reason the standoff bound is: a counter that
# never advances hangs the suite instead of failing it.
status="$( ( cd "$REPO" && timeout 120 "$LOOP" "$REPO" --eval ) > "$ROOT/out.txt" 2>&1; echo $? )"
check "findings on one file, iteration after iteration, stop the run" 1 "$status"
# The count is in the assertion, not just the file: measured with the bound
# mutated to 99, a run that stopped on the ninety-ninth round still satisfied
# "it stopped and said file.txt", so that assertion pinned nothing.
case "$(cat "$ROOT/out.txt")" in
  *"the last 3 reviews all found something in file.txt"*) ok=0 ;; *) ok=1 ;;
esac
check "it stops on the third round and names the file" 0 "$ok"
drop_fixture

# Only a file and line number names the file a finding is about. A reviewer's
# hypothesis line and its bold labels also open with a word and a colon, and
# they recur in every review whatever file the finding names.
new_fixture
export STUB_MODE=runs STUB_RUNS=4
export STUB_ANSWER="FAIL
- file@N@.txt:1 — the widget count is off by one
- **Setup:** a widget list of two
hypothesis: the count may be off elsewhere too"
status="$( ( cd "$REPO" && timeout 120 "$LOOP" "$REPO" --eval ) > "$ROOT/out.txt" 2>&1; echo $? )"
grep -q "reviews all found something in" "$ROOT/out.txt"
check "findings on a new file each round never stop the run as one file" 1 $?
unset STUB_MODE STUB_RUNS STUB_ANSWER
drop_fixture

# --- what the session says about its own work is heard first ---
#
# BLOCKED and DONE are statements a session makes on purpose; the same-file
# bound is a heuristic read off the reviewer. A run that reaches a real stop
# condition takes it, and never reports a latch instead.
new_fixture
export STUB_MODE=runs
export STUB_RUNS=3
export STUB_ANSWER="FAIL
- file.txt:1 — the same thing again"
status="$(run_loop)"
check "a blocked handoff stops cleanly even with three findings on one file" 0 "$status"
case "$(cat "$ROOT/out.txt")" in *"the handoff is blocked"*) ok=0 ;; *) ok=1 ;; esac
check "it stops on the block rather than on the bound" 0 "$ok"
drop_fixture

# --- a path in a finding is a name, not a pattern ---
#
# The findings file is written by a model reading the repository, so what it
# puts before the colon is text rather than a checked path. Left unquoted it
# would be split and then glob-expanded against whatever directory the loop is
# standing in, and one entry carrying a `*` would silently become several.
new_fixture
export STUB_MODE=commit
export STUB_ANSWER="FAIL
- *.txt:1 — a finding whose path reads as a pattern"
status="$( ( cd "$REPO" && timeout 120 "$LOOP" "$REPO" --eval ) > "$ROOT/out.txt" 2>&1; echo $? )"
check "a finding path carrying a glob still stops the run at the bound" 1 "$status"
case "$(cat "$ROOT/out.txt")" in
  *"the last 3 reviews"*) ok=0 ;; *) ok=1 ;;
esac
check "it counted three rounds rather than expanding the pattern" 0 "$ok"
drop_fixture

# --- each iteration records the range of commits its session produced ---
#
# Joining a session to its commits by timestamp is wrong the moment a session
# amends: the commit it replaced becomes unreachable from HEAD, so a reading
# that walks `git log` attributes the work to whichever later session amended
# it, and the session that did the work looks like it produced nothing. The
# range is exact and the driver already holds both ends of it.
new_fixture
export STUB_MODE=blocked
# A clean review, so the blocked session is not sent back for another and the
# one record is the whole run.
export STUB_ANSWER=PASS
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
status="$(run_loop --logs "$ROOT/logs")"
check "recording the range leaves the run's exit code alone" 0 "$status"
check "the iteration wrote one record" 1 \
  "$(find "$ROOT/logs" -name 'iter-*-1.json' | wc -l | tr -d ' ')"
RECORD="$(find "$ROOT/logs" -name 'iter-*-1.json' | head -1)"
read -r GOT_BEFORE GOT_AFTER GOT_COMMITS <<EOF
$(python3 -c "
import json, sys
r = json.load(open(sys.argv[1]))
print(r['head_before'], r['head_after'], r['commits'])
" "$RECORD")
EOF
check "the record names the commit the session started from" "$BEFORE" "$GOT_BEFORE"
check "the record names where the session left HEAD" \
  "$(git -C "$REPO" rev-parse HEAD)" "$GOT_AFTER"
check "the record counts what the session added" 1 "$GOT_COMMITS"
drop_fixture

# --- the record says which findings file its session was handed ---
#
# Which sessions were working from a review rather than from the handoff is the
# split that separates a loop feeding on its own scaffolding from one building
# the project. Recovering it from the filename stamps works only while findings
# and run files happen to share one, so the driver writes down what it handed.
new_fixture
export STUB_MODE=runs
export STUB_RUNS=3
export STUB_ANSWER_FIRST="FAIL
- file.txt:1 — a finding the next session is handed"
export STUB_ANSWER="PASS"
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
check "a run that hands findings on still exits 0" 0 "$status"
HANDED="$(basename "$(find "$ROOT/logs" -name 'findings-*-1.md' | head -1)")"
check "the first session was handed nothing" null \
  "$(python3 -c "
import json, sys
print(json.dumps(json.load(open(sys.argv[1]))['findings_in']))
" "$(find "$ROOT/logs" -name 'iter-*-1.json' | head -1)")"
check "the second session records the findings it was handed" "\"$HANDED\"" \
  "$(python3 -c "
import json, sys
print(json.dumps(json.load(open(sys.argv[1]))['findings_in']))
" "$(find "$ROOT/logs" -name 'iter-*-2.json' | head -1)")"
unset STUB_RUNS STUB_ANSWER_FIRST STUB_ANSWER
drop_fixture

# --- a session that amends still gets its work counted ---
#
# This is the case the record exists for. The commit the session started from is
# unreachable once it amends, so anything reading `git log` afterwards sees one
# commit dated at the amend and credits it to whoever was running then.
new_fixture
export STUB_MODE=amendwork
BEFORE="$(git -C "$REPO" rev-parse HEAD)"
status="$(run_loop --logs "$ROOT/logs")"
check "an amending session runs to a clean stop" 0 "$status"
check "the amend left the commit it replaced unreachable" 1 \
  "$(git -C "$REPO" merge-base --is-ancestor "$BEFORE" HEAD; echo $?)"
check "the session that amended is credited with the work" 1 \
  "$(python3 -c "
import json, sys
print(json.load(open(sys.argv[1]))['commits'])
" "$(find "$ROOT/logs" -name 'iter-*-1.json' | head -1)")"
check "and the range starts where the session did" "$BEFORE" \
  "$(python3 -c "
import json, sys
print(json.load(open(sys.argv[1]))['head_before'])
" "$(find "$ROOT/logs" -name 'iter-*-1.json' | head -1)")"
drop_fixture

# macOS ships a python3 that command -v finds and that only prints this when
# run. The loop needs python3 to record how each session ended, so finding out
# after the first session throws that session's work past the reviewer.
new_fixture
cat > "$ROOT/bin/python3" <<'STUB'
#!/usr/bin/env bash
echo "error: tool 'python3' not found" >&2
exit 1
STUB
chmod +x "$ROOT/bin/python3"
check "a python3 that does not run stops the loop" 1 "$(run_loop)"
check "before any session starts" no \
  "$([ -e "$ROOT/last-prompt.txt" ] && echo yes || echo no)"
check "and says python3 is what is missing" yes \
  "$(grep -q 'python3 does not run' "$ROOT/out.txt" && echo yes || echo no)"
drop_fixture

# --- a session that changes only words is not reviewed again ---
#
# A reviewer finding about a comment or a document is fixed by changing words,
# and reviewing that change sends the next session back for the next wording
# nit, one whole session per round.
new_fixture
export STUB_MODE=prosefix
export STUB_ANSWER=PASS
status="$(run_loop)"
check "a run whose last session changed only words ends cleanly" 0 "$status"
check "only the session that changed code was reviewed" 1 "$(cat "$STUB_EVAL_COUNT_FILE" 2>/dev/null || echo 0)"
check "the run says it skipped the review of words" yes \
  "$(grep -q 'changed only comments and documents' "$ROOT/out.txt" && echo yes || echo no)"
drop_fixture

# --- a reviewer's answer survives a second turn after it ---
#
# A reviewer that left a command running in the background is woken when it
# finishes and answers again, in a sentence about the command. The findings are
# in the first answer, and the next session has to be handed them.
new_fixture
export STUB_MODE=runs
export STUB_RUNS=2
export STUB_ANSWER="FAIL
- file.txt:1 — the widget count is off by one"
export STUB_EVAL_FOLLOWUP="The background grep was stopped. The review still stands as FAIL with one finding."
mkdir -p "$ROOT/logs"
status="$(run_loop --logs "$ROOT/logs")"
unset STUB_EVAL_FOLLOWUP
check "a reviewer woken for a second turn still lets the run end cleanly" 0 "$status"
grep -q "the widget count is off by one" "$ROOT/logs"/findings-*.md 2>/dev/null
check "the findings file keeps the finding from before the second turn" 0 $?
case "$(tr '\n' ' ' < "$STUB_PROMPT_FILE")" in *"the widget count is off by one"*) ok=0 ;; *) ok=1 ;; esac
check "the next session is handed the finding from before the second turn" 0 "$ok"
drop_fixture

# --- words alongside a line of code are still reviewed ---
new_fixture
export STUB_MODE=prosefix STUB_PROSE_ALSO_CODE=1
export STUB_ANSWER=PASS
status="$(run_loop)"
check "a run whose last session changed words and code ends cleanly" 0 "$status"
check "both sessions that changed code were reviewed" 2 "$(cat "$STUB_EVAL_COUNT_FILE" 2>/dev/null || echo 0)"
unset STUB_PROSE_ALSO_CODE
drop_fixture

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
