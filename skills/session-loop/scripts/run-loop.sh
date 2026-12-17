#!/usr/bin/env bash
#
# Run a long build as a series of fresh Claude Code sessions.
#
# Each iteration starts a new `claude -p` process whose entire input is a
# handoff file, waits for it to exit, and then decides what to do next by
# looking at the repository — never at the transcript. That is what keeps the
# driver itself free of context: it holds nothing between iterations, so it
# never becomes the session it was meant to replace.
#
# A session works until its own context reaches the handoff threshold, not
# until it has done one thing. Re-orientation is the fixed cost of every fresh
# session, so a session that stops early pays it again for nothing.
#
# The loop stops when the session changed nothing, when two sessions in a row
# only rewrote the handoff, when the handoff says it is blocked, when a session
# does not finish, or when a session fails — never on a count. It runs until
# the work is done or a session needs a person.
#
# Usage:
#   run-loop.sh [REPO] [options]
#
#   --handoff FILE        handoff file, relative to REPO (default: HANDOFF.md)
#   --handoff-at N        context at which a session hands off (default: 170000)
#   --model NAME          model for each session (default: claude-opus-5-5)
#   --eval-model NAME     model for the reviewer that reads each session's diff
#                         (default: claude-opus-5-5, at medium effort)
#   --no-eval             do not run the reviewer between sessions
#   --also-watch DIR      another repository the sessions work in; a changed
#                         tree there counts as progress, the reviewer reads
#                         its diff too, and uncommitted work there stops the
#                         run. Repeat it for each repository
#   --permission-mode M   bypassPermissions (default), acceptEdits, dontAsk, ...
#   --logs DIR            where to keep each run's JSON summary
#                         (default: ~/.claude/session-loop/REPO_NAME)
#   --dry-run             print the command each iteration would run, and stop
#
# The handoff file is not data. Every iteration feeds it to a session as that
# session's instructions, with no person in between, so anyone who can write to
# it decides what the loop does next. Run this only where write access to the
# repository already means trust, and read the warning under "Permissions" in
# references/driver-loop.md before choosing a permissive mode.

set -euo pipefail

REPO="."
HANDOFF="HANDOFF.md"
# Where a session hands off, in context tokens. A safety rail set by the
# operator, not a cost knob. session_budget.py holds the same number.
#
# The operator's own PostToolUse hook in ~/.claude/settings.json is what holds a
# session to it, and it carries its own copy of the number. The driver registers
# no hook, so a tool call inside a worker runs the check once rather than twice.
# Raising this with --handoff-at moves what the worker is told and self-checks
# against; what the hook blocks at moves only in that settings file.
HANDOFF_AT=170000
# The loop exists to commit unattended, and a headless session cannot answer a
# permission prompt — the prompt becomes a silent denial, HEAD never moves, and
# the run halts within two sessions. bypassPermissions is the one mode under
# which the session's own commit is not prompted. This is why the file is a
# program the loop runs, not a note it reads: see "Permissions" in the reference.
PERMISSION_MODE="bypassPermissions"
# Opus 5.5. The `opus` alias resolves to whatever the latest Opus is when it runs,
# which would change the driver under a long run, so the full id is pinned.
# Override with --model.
MODEL="claude-opus-5-5"
# After each iteration a second session reads the diff the first one just made,
# with no memory of writing it and no tools to change it. The builder is the
# worst-placed reader of its own work, and it was reading it at the fullest and
# so most expensive part of its context.
#
# The builder's model at medium effort. It is the only reader in the loop that
# did not write the code, and on sonnet it still failed a third of the diffs
# that had passed both inline reviews; see "The second reader" in the
# reference.
EVAL_MODEL="claude-opus-5-5"
EVAL_EFFORT="medium"
# A subscription defaults the cache to a one-hour lifetime, whose writes bill at
# twice the base input rate. The loop's turns run seconds apart, so nothing here
# needs an entry to survive five minutes, and the hour is bought for nothing.
# Exported rather than set in the hook settings, which the reviewer below is
# launched without.
export CLAUDE_CODE_PROMPT_CACHE_TTL="5m"
EVAL=1
WATCHED=()
LOGS=""
DRY_RUN=0

BUDGET_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/session_budget.py"

die() { printf 'run-loop: %s\n' "$1" >&2; exit 1; }
say() { printf '\n=== %s\n' "$1"; }

# The header comment IS the help text. Reading it to the first line of code
# means the two cannot drift apart as the header grows.
usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
}

# An option whose value is missing takes the next option as its value and the
# loop goes quietly wrong, so every value-taking option checks first.
need_value() { [ "$#" -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --handoff)          need_value "$@"; HANDOFF="$2"; shift 2 ;;
    --handoff-at)       need_value "$@"; HANDOFF_AT="$2"; shift 2 ;;
    --model)            need_value "$@"; MODEL="$2"; shift 2 ;;
    --eval-model)       need_value "$@"; EVAL_MODEL="$2"; shift 2 ;;
    --no-eval)          EVAL=0; shift ;;
    --also-watch)       need_value "$@"; WATCHED+=("$2"); shift 2 ;;
    --permission-mode)  need_value "$@"; PERMISSION_MODE="$2"; shift 2 ;;
    --logs)             need_value "$@"; LOGS="$2"; shift 2 ;;
    --dry-run)          DRY_RUN=1; shift ;;
    -h|--help)          usage; exit 0 ;;
    -*)                 die "unknown option: $1" ;;
    *)                  REPO="$1"; shift ;;
  esac
done

# The threshold reaches a session as part of its instructions, so it is checked
# here rather than trusted there.
case "$HANDOFF_AT" in "" | *[!0-9]*) die "--handoff-at must be a whole number, got: $HANDOFF_AT" ;; esac
[ "$HANDOFF_AT" -ge 1 ] || die "--handoff-at must be at least 1"

# Both model names end up as arguments to `claude`, so they are checked at the
# door rather than trusted downstream. Without this, a name carrying a space
# smuggles a second flag onto that command line — "sonnet --dangerously-skip-
# permissions" is one word to the operator and two arguments to the shell.
# A model id is letters, digits, dots, dashes and underscores and nothing else.
for pair in "--model|$MODEL" "--eval-model|$EVAL_MODEL"; do
  case "${pair#*|}" in
    "" | *[!A-Za-z0-9._-]*)
      die "${pair%%|*} must be a model name, got: ${pair#*|}" ;;
  esac
done

command -v claude >/dev/null 2>&1 || die "claude is not on PATH"
# Run it rather than look it up: macOS's stub passes command -v.
python3 -c '' </dev/null >/dev/null 2>&1 \
  || die "python3 does not run; put a working one first on PATH"
[ -d "$REPO" ] || die "no such directory: $REPO"
REPO="$(cd "$REPO" && pwd)"
git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1 || die "not a git repository: $REPO"
git -C "$REPO" rev-parse -q --verify HEAD >/dev/null || die "no commit yet in $REPO"
for n in ${WATCHED[@]+"${!WATCHED[@]}"}; do
  [ -d "${WATCHED[$n]}" ] || die "no such directory: ${WATCHED[$n]}"
  WATCHED[$n]="$(cd "${WATCHED[$n]}" && pwd)"
  git -C "${WATCHED[$n]}" rev-parse --git-dir >/dev/null 2>&1 \
    || die "not a git repository: ${WATCHED[$n]}"
  git -C "${WATCHED[$n]}" rev-parse -q --verify HEAD >/dev/null \
    || die "no commit yet in ${WATCHED[$n]}"
done

HANDOFF_PATH="$REPO/$HANDOFF"
[ -s "$HANDOFF_PATH" ] || die "handoff file is missing or empty: $HANDOFF_PATH"

# Logs live outside the repository by default. The loop reads `git status` to
# decide whether the previous session finished cleanly, so anything it writes
# inside the working tree would read as unfinished work.
if [ -z "$LOGS" ]; then
  # A run summary carries the session's final message, and the directory names
  # say which repositories are being worked on. Both belong to their owner, the
  # way Claude Code already keeps ~/.claude/projects. A directory the caller
  # named is theirs, and its permissions stay as they set them.
  mkdir -p "$HOME/.claude/session-loop"
  chmod 700 "$HOME/.claude/session-loop"
  LOGS="$HOME/.claude/session-loop/$(basename "$REPO")"
  mkdir -p "$LOGS"
  chmod 700 "$LOGS"
else
  mkdir -p "$LOGS"
fi
LOGS="$(cd "$LOGS" && pwd)"
case "$LOGS" in
  "$REPO" | "$REPO"/*)
    git -C "$REPO" check-ignore -q "$LOGS" \
      || die "--logs is inside the repository and not gitignored: $LOGS
       The loop reads git status to tell finished work from half-applied work,
       and its own files would look like the latter. Move it out, or ignore it."
    ;;
esac

# The contract every session runs under. Appended to the handoff so the
# handoff itself stays a plain continuation prompt a human can also paste.
protocol() {
  cat <<PROTOCOL

---

You are one iteration of an unattended loop. Eight rules govern how you work.

Load the skill the work matches before you start the work, not after. Code or a
comment in any language loads writing-code; the test that opens a piece of work
loads tdd-cycle; the reviews load quick-review, and security-review when
writing-code says the diff needs one; the commit message loads git-commit. The
handoff you were handed may name skills of its own, and that list is not the
whole of it: it was written by a session that named the skills it happened to
load, so a skill missing from it is not a skill the work does not need. Measured on the run that prompted this line: a session
loaded three skills, every one of them named by its handoff and none of them
writing-code, which the handoff did not name; of the thirteen lines it added to
the code, ten were comment.

Commit as you go and leave the tree clean. Committing here is already
authorized: the operator started this loop knowing that it commits. That
authority covers amending too — a commit you made in this session, and the
unfinished commit an earlier session left for you to carry on from, because that
commit is a note about where the work got to and you are the one continuing it.
Build on top of a commit that finished its piece of work rather than rewriting
it. There is nobody present to ask, so finish the commit rather
than stopping to ask.

Pushing is not part of this. Do not push, do not ask whether to push, and do not
look for a remote to work out whether pushing would matter. The operator handles
that outside the loop, so there is nothing for you to decide and nothing to report about it
either way — commit, and carry on as though the subject had not come up.

Ask how full you are at four points: after each commit, before you start the
reviews a piece of work owes, after the probing that opens one, and when a
review hands back a finding, before you load any skill to fix it.

    python3 $BUDGET_SCRIPT --self --handoff-at $HANDOFF_AT

Skip the check below about a hundred thousand context. Asking is itself a whole
turn at whatever your context already is, and down there the answer cannot be
anything but keep going.

It prints your context so far and one of three answers. On "keep going", carry on
here: you have already paid to load this context, and a fresh session would
spend about a hundred thousand tokens re-reading its way back to where you
already are. Beside that answer it prints the room left and what a handoff
through clear-task cost when it was measured. That is information about what
your own handoff will cost once the answer changes, not a second answer, so do
not stop early on it. Measured: a run's readings said "keep going" up to 140,372
of 170,000 and the session handed off anyway at about 157,000, on its own guess
of what the next step would cost.

On "finish the step you are on", the room left is under what a handoff costs.
Finish the step in hand, commit it, write HANDOFF.md through the clear-task
skill, and stop. Do not start another task. Measured: told "keep going; 8,818 of
room", a session started a new task and ended 11,571 over the ceiling.

On "hand off", stop where you are. You do not have to finish the piece of work
first — inside this loop a commit records where you got to, and does not have to
mean the work is finished and reviewed. Commit what you have with a subject that
says it is unfinished, then write $HANDOFF through the clear-task skill as the
continuation prompt for the next fresh session: the same thing you would write
for a person picking this up cold, and on top of that, exactly where in the
cycle you stopped and what the piece of work still owes — the test that is
written and failing, the reviews not yet run, what the probe showed. The next
session amends that commit or builds on it.

If that unfinished commit leaves code that still reads or calls something the
commit removed, and a later card fixes it, name that file in the unfinished
commit's message and say later work fixes it, giving no card id, since
git-commit keeps card ids out of messages. The reviewer reads the commit message and never
the handoff, so it reports again anything the message does not call unfinished,
and three such reports on one file stop the run. The session that finishes the
work amends the commit and drops the note with it.

Hand off on the same terms when one check has failed three times running,
whatever your context number says. Count a single command — the same test, the
same build, the same query — failing a third time after two attempts to fix it.
A different command failing starts the count over; the same command failing with
a new error does not. Commit what you have as unfinished and write $HANDOFF
naming that command, its latest output, and each fix you already tried, so the
next session does not spend its first turns repeating them.

Stopping just before the reviews is a good place to stop rather than a lapse.
Review turns cost the most where the context is fullest. A session reads its own
diff for what it meant to write; a fresh session reads the same diff for what it
says.

This rule holds inside the loop and nowhere else. Outside it, a piece of work is
finished and reviewed before it is committed, and nothing here changes that.

Run the reviews a piece of work owes yourself rather than handing them to a
subagent. You will read every finding one returns and act on it, so the diff
arrives in this context anyway and the subagent's reading of it is paid for
twice. In the run that prompted this line, eight review subagents read more than
the session that spawned them, and the session hit the usage limit before it
could commit. The one exception is the stages of a staged quick-review before its
cross-group stage: they may run as parallel fresh agents that write their notes
to disk, as quick-review's details/stages.md says, because you read their notes
and never their diff.

Apply the same test to anything else you might delegate: if you will open what the
subagent opened, keep the work here. Below about a hundred thousand context, keep
it here whatever the job, unless the subagent would be reading something you were
never going to read yourself — a subagent opens near 21,700 and climbs for
fourteen turns before it can say anything useful, so short of that your own turns
are the cheaper ones and no job is big enough to change it. Above it a long job
can earn the climb back, but only once you are close to the handoff line, and
even there the answer is not a subagent: carry on here until the check tells you
to hand off, and let the next session take the job. It pays the same climb and
keeps what it builds, where a subagent pays it and throws it away the moment it
answers you.

When something has to finish before you can go on — a build, a test run, a
command you sent to the background — wait for it in one call that blocks until it
is done. Do not sleep and look again, and do not ask repeatedly whether it has
finished. Every look costs a whole turn, and a turn re-reads everything you have
read so far: one session spent forty turns and four million tokens doing nothing
but checking, which was a third of everything it read that session.

That one call has to run in the foreground of this turn. Do not put the job in
the background and end your turn to wait for a notification. This session is a
single prompt with no turn after this one, so ending your turn ends the
session, and the commit or the review that job was gating never happens.
Measured on 2026-08-19: a session extracted a function, armed its mutation run
in the background, ended the turn to wait, and stopped there with the work
uncommitted and its handoff unwritten, which halted the run on a dirty tree at
the next iteration.

Before your last turn ends, stop every background command you started, a demo
server included. A background command keeps this session open until it exits,
and whoever runs the demo starts a server of their own. Measured on 2026-10-12:
a worker left a demo server running with a one-hour limit and sat idle for 57
minutes after writing its handoff.

You have no mail, chat, or calendar tools: the driver blocks the Gmail, Slack,
and Google Calendar tools. Never operate a mailto:, tel:, or sms: link.

You are on the driver model. When you hand a piece of work to a subagent, match
the model to the task: Haiku for wide or mechanical passes where only the answer
matters, Sonnet for work that needs judgment you will not re-read yourself, and
the driver model for the reasoning you keep in this session. If the choice
between two models is close, pick the more capable one — a wrong result is
re-done at full price, so saving tokens on a close call buys nothing.

If you cannot proceed without a decision only the operator can make, commit what
you have the same way — unfinished, and saying so — then make the first line of
$HANDOFF read "BLOCKED: " followed by one sentence naming the decision, leave the
rest of the file as it is, and stop. The loop will halt and wait for a person,
unless the reviewer finds something in your last commit: then a session is
handed that first, and the question waits until it is fixed.
Commit first or your question is never read: the driver only looks at the first
line of $HANDOFF at the start of an iteration, so a session that raises one
without committing is caught by the did-anything-change test first, and the run
stops saying the session changed nothing rather than saying what you asked.

Which piece of work comes next is not a decision like that. Take the one that
unblocks the most of what is left, and where nothing waits on anything else,
take any of them and say in $HANDOFF which you took. Nobody is holding a
preference between them, and a run stopped on that question sits idle until
someone happens to look.

That is the order of work already agreed and nothing wider. Whether the
operator agrees to a slice's scope or to the stories inside it is not an
ordering question and never yours to decide: where a template stops for
their approval, stop there too and write the BLOCKED line above.

When the card you just moved was the slice's last, follow tdd-cycle step 4d and
invoke demo-task, whatever the handoff's next steps say. demo-task writes the
BLOCKED line itself once its demo exists and has been walked. Never write
BLOCKED only to ask for a demo: the supervisor then has nothing to show the
operator and sends the run back to build one.

When the work walks a list that can take more than one session, such as the
pages of a review pass, keep the list in $HANDOFF as "- [ ]" lines and mark each
item you finish "- [x]". A session that commits nothing counts as progress only
when it marks more items done, so a pass that finds nothing to fix is stopped
partway unless its list is in $HANDOFF.

If instead you have finished everything the handoff asks for and there is no
next piece of work left, make the first line of $HANDOFF read "DONE" — on its
own or followed by one sentence — and stop. The loop will halt and report the
work complete, rather than reading a finished project as a session that failed
to commit.

You are already inside the loop, so do not start another one: do not invoke the
session-loop skill and do not run run-loop.sh.
PROTOCOL
}

# Succeeds when every diff it is given changes only documents and comment
# lines, taking pairs of a repository and a range. A comment shape it does not
# know counts as code, so the reviewer still reads that diff.
changes_only_prose() {
  while [ "$#" -gt 1 ]; do
    git -C "$1" diff -U0 --no-color --no-ext-diff "$2" -- . \
      ':(exclude)*.md' ':(exclude)*.markdown' ':(exclude)*.rst' ':(exclude)*.adoc' \
    | awk '
        /^(\+\+\+|---) / { next }
        /^[+-]/ {
          line = substr($0, 2)
          sub(/^[ \t]+/, "", line)
          if (line == "") next
          if (line ~ /^(\/\/|\/\*|\*\/|\* |\*$|# |#$|-- |--$|<!--|-->|\{\/\*)/) next
          code = 1
          exit
        }
        END { exit code }' || return 1
    shift 2
  done
}

# What the evaluator is asked. It gets no handoff and no protocol: it is not
# continuing the work, it is reading one diff cold. Naming the shapes worth
# reporting keeps it off style and off work the commit already says is
# unfinished on purpose, which is most of what an unaimed reviewer returns.
eval_prompt() {
  local range="$1"
  shift
  cat <<EVALPROMPT
You are reading the commits in the range $range of the repository you are standing
in. You did not write them. Investigate only: report what you find, do not fix
it.

Start with \`git diff $range\` and read whatever surrounding code you need to judge
what you see there. You have a shell, and running something is often the
shortest way to answer a question about this diff — run the project's own test
command, check what a value actually holds, count what a string actually
contains. Run nothing this review does not need, and nothing that installs,
fetches, deploys, or reaches the network. Leave the repository exactly as you
found it: no commits, no edits, no files added or removed. To try a change,
such as a mutation that shows whether a test catches a bug, copy the working
tree into a temporary directory and change the copy. Put scratch files in a
temporary directory. If .claude/skills/project-mutation-testing/SKILL.md exists
in this repository, read it before you try any mutation, and follow it.
EVALPROMPT
  if [ "$#" -gt 0 ]; then
    printf '\nThe same session also committed in these repositories. Read each diff\n'
    printf 'the same way, and leave these repositories exactly as you found them too:\n'
    while [ "$#" -gt 1 ]; do
      printf -- '- `git -C %q diff %s..HEAD`\n' "$1" "$2"
      shift 2
    done
  fi
  cat <<EVALPROMPT

Report only what you can point at a file and line for:
- the code does not do what its own name, docstring or comment says it does
- a caller of something that changed would now get back something it does not
  expect
- a value that nothing checked reaches a shell, a query, or a file path
- a test whose assertion is weaker than the behaviour its name claims

If a finding is a race or a deadlock between two writers, run the pair and
report two things: the error the user sees, and each row that ends wrong or
lost. If the database aborts one transaction, every row stays as the other
writer left it, and the user can retry, it is not a finding.

For each finding, name what executes that code and when it last ran — the
caller, the recipe, the test, the request path. If you cannot find anything
that reaches it, say so on that finding's line. You are not judging whether the
finding is worth fixing; you are handing over the fact that decides it.

For each finding, also name who produces the input that triggers it when the
product is used as intended, and the source that shows it: a shipped or common
default, the documentation of the product or of the tool it reads, a bug report,
or what an attacker gains. Leave out a finding whose input you built yourself to
show the mechanism and nobody in that list produces.

If a finding is a document, comment, commit message, or test name that says
something the code does not do, list every other statement in the range's
documents, comments, commit messages, and test names that the range's changes
make false, not only the one you met first.

For each finding, also name in one sentence the mechanism that makes it wrong,
grep the repository for that mechanism, and list on the finding's line every
other file and line where it occurs, or "no other place" with the grep you ran.

Do not report style, naming preferences, formatting, or work that the commit
message itself says is unfinished on purpose.

Answer with PASS alone on the first line if you found nothing worth fixing.
Otherwise put FAIL alone on the first line, then one line per finding, each
beginning with the file and line it is about.
EVALPROMPT
}

say "repo $REPO"
printf 'handoff   %s\n' "$HANDOFF_PATH"
printf 'logs      %s\n' "$LOGS"
printf 'sessions  until the work is done or one needs you, each handing off at %s context\n' "$HANDOFF_AT"

# No iteration cap: the loop runs until a session hands off blocked, commits
# nothing, does not finish, or fails — the real conditions, not a count. Every
# way out is an explicit exit inside the loop, so there is nothing after it.
# What the last iteration's evaluator found, waiting to go in front of the next
# session's handoff. It rides in the prompt rather than in a file in the repo:
# writing it into the tree would leave it dirty, and the dirty-tree gate below
# would then halt the run on the evidence the loop had just produced.
PENDING_FINDINGS=""
# The path behind that text, so an iteration records which review it worked
# from rather than leaving it to be inferred from filenames afterwards.
FINDINGS_IN=""
# How many times a session may declare the work finished over a reviewer that
# disagrees before the run stops and asks for a person. Two, because one
# re-send covers the ordinary case — the reviewer caught something real on the
# last commit and the next session fixes it — and a second disagreement after
# that is the two of them not converging, which spending more will not end.
MAX_DONE_OVERRIDES=2
DONE_OVERRIDES=0
# The same bound for a session that hands off BLOCKED over unfixed findings.
MAX_BLOCKED_OVERRIDES=2
BLOCKED_OVERRIDES=0
# MAX_DONE_OVERRIDES for the case where nobody claims to be finished. Three,
# because two findings running on one file is a fix that needed a second pass
# and a third is the two of them circling it. Measured on the run that prompted
# it: three iterations and about ten million weighted tokens went into the
# failure semantics of a one-shot script whose job had finished two iterations
# earlier, and every finding along the way was correct.
MAX_SAME_FILE_FINDINGS=3
LATCHED_PATHS=""
LATCH_COUNT=0
# Stops the run when the first line of the handoff is BLOCKED, naming the
# reviewer's findings that no session will now be handed, and any work the
# blocking session left uncommitted. Also read after a session that moved no
# tree: git ignores the handoff, so a session that only writes the question
# looks exactly like one that changed nothing.
stop_if_blocked() {
  head -n 1 "$HANDOFF_PATH" | grep -q '^BLOCKED:' || return 0
  printf 'stopping: the handoff is blocked.\n  %s\n' "$(head -n 1 "$HANDOFF_PATH")"
  if [ -n "$PENDING_FINDINGS" ]; then
    printf 'the reviewer found something in the last commit that no session has acted on:\n  %s\n' \
      "$FINDINGS_IN"
  fi
  LEFTOVER="$(uncommitted_work)"
  if [ -n "$LEFTOVER" ]; then
    printf 'it also left work uncommitted, which needs a person before anything else runs:\n%s\n' "$LEFTOVER"
    exit 1
  fi
  exit 0
}

# Seconds until the usage limit a run summary names resets, on stdout. Exit 1
# when the summary is not a usage limit; exit 2, with the limit's own words on
# stdout, when its reset time cannot be read. Read whatever claude's exit status
# was: on a limit it exits 1 with the reset time in the JSON, so the status alone
# reports an hour the run could have slept through as a failure.
seconds_until_reset() {
  python3 - "$1" <<'RESET'
import json, re, sys
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

NOT_A_LIMIT = 1
UNREADABLE = 2

try:
    with open(sys.argv[1]) as fh:
        result = json.load(fh)
except Exception:
    sys.exit(NOT_A_LIMIT)
if result.get("api_error_status") != 429:
    sys.exit(NOT_A_LIMIT)

# "You've hit your session limit · resets 10:20pm (America/Chicago)", or for
# the weekly limit "resets Aug 13 at 8am (America/Chicago)".
text = str(result.get("result", ""))
named = re.search(r"resets (.+?) \(([^)]+)\)", text)
when = named and re.fullmatch(
    r"(?:(\w{3}) (\d{1,2}) at )?(\d{1,2})(?::(\d{2}))?(am|pm)", named.group(1))
try:
    zone = ZoneInfo(named.group(2)) if named else None
except Exception:
    zone = None
if not (named and when and zone):
    print(text)
    sys.exit(UNREADABLE)

month, day, hour, minute, half = when.groups()
now = datetime.now(zone)
reset = now.replace(hour=int(hour) % 12 + (12 if half == "pm" else 0),
                    minute=int(minute or 0), second=0, microsecond=0)
# The time named is rounded to ten minutes, so one a few minutes gone is a
# limit that has just lifted, not one that lifts tomorrow.
if month:
    reset = reset.replace(month=datetime.strptime(month, "%b").month, day=int(day))
    if reset < now - timedelta(days=1):
        reset = reset.replace(year=reset.year + 1)
elif reset < now - timedelta(minutes=10):
    reset += timedelta(days=1)
wait = (reset - now).total_seconds()
if wait > 8 * 86400:
    print(text)
    sys.exit(UNREADABLE)
print(max(0, int(wait)) + 60)
RESET
}

watched_trees() {
  local dir
  for dir in ${WATCHED[@]+"${WATCHED[@]}"}; do
    git -C "$dir" rev-parse 'HEAD^{tree}'
  done
}

uncommitted_work() {
  local dir status
  git -C "$REPO" status --porcelain
  for dir in ${WATCHED[@]+"${WATCHED[@]}"}; do
    status="$(git -C "$dir" status --porcelain)"
    if [ -n "$status" ]; then
      printf '%s:\n%s\n' "$dir" "$status"
    fi
  done
}

ticked_lines() {
  grep -cE '^[[:space:]]*- \[[xX]\]' "$HANDOFF_PATH" || true
}

# bd keeps the board outside the git tree, so a session whose only work is
# moving a card leaves the tree exactly as it found it.
board_state() {
  ( cd "$REPO" && bd list --all --json 2>/dev/null ) | python3 -c '
import json, sys
try:
    rows = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for row in sorted(rows, key=lambda r: r["id"]):
    print(row["id"], row["status"])
' || true
}

# A session walking a demo commits nothing and moves no card. The step it adds
# lands in the gitignored walk record that the handoff names on a WALK: line.
walk_path() {
  local path
  path="$(sed -n 's/^WALK:[[:space:]]*//p' "$HANDOFF_PATH" | head -n 1)"
  [ -n "$path" ] || return 0
  case "$path" in /*) printf '%s\n' "$path" ;; *) printf '%s\n' "$REPO/$path" ;; esac
}

wait_out_limit() {
  printf '  %s hit the usage limit; it resets in %s minutes. Waiting, then trying once more.\n' \
    "$1" "$(($2 / 60))"
  sleep "$2"
}

i=0
HANDOFF_ONLY_RUNS=0
while :; do
  i=$((i + 1))
  say "iteration $i"

  # Checked every iteration, not once before the first. Each session rewrites
  # this file, and the handoff is gitignored, so a session that empties or
  # deletes it leaves no trace in `git status` — the next session would be
  # handed the protocol and no work at all, and the run would look healthy.
  # The first iteration is already covered before any directory is created,
  # which is why this message can assume a session has run.
  [ -s "$HANDOFF_PATH" ] || die "handoff file is missing or empty: $HANDOFF_PATH
       The last session was supposed to rewrite it and left nothing behind."

  # A question for the operator does not excuse the commit before it. Measured
  # on one project's S3 run: a session committed, wrote BLOCKED to ask for a demo,
  # and the reviewer found a test in that commit that could not fail. The run
  # stopped with the finding unread, and the operator was asked to watch a demo
  # resting on it. So BLOCKED goes back for another session while findings are
  # pending, bounded the same way DONE is. A dirty tree skips this, because
  # stop_if_blocked is what names the uncommitted work beside the question, and
  # so does a reviewer already circling one file: the question outranks that
  # bound, and sending the session back would only let the bound fire first.
  if head -n 1 "$HANDOFF_PATH" | grep -q '^BLOCKED:' \
     && [ -n "$PENDING_FINDINGS" ] \
     && [ "$BLOCKED_OVERRIDES" -lt "$MAX_BLOCKED_OVERRIDES" ] \
     && [ "$LATCH_COUNT" -lt "$MAX_SAME_FILE_FINDINGS" ] \
     && [ -z "$(uncommitted_work)" ]; then
    BLOCKED_OVERRIDES=$((BLOCKED_OVERRIDES + 1))
    printf '  the handoff is blocked, but the reviewer found something in the last commit.\n'
    printf '  Sending it back rather than stopping (%s of %s).\n' \
      "$BLOCKED_OVERRIDES" "$MAX_BLOCKED_OVERRIDES"
    PENDING_FINDINGS="The handoff below is blocked on a question for the operator. Fix what
the reviewer found, commit, keep its BLOCKED line as the first line, and stop.
Do not try to answer the question yourself.

$PENDING_FINDINGS"
  else
    stop_if_blocked
  fi

  # A finished project is a clean stop, not a failure. Without this a session
  # that has done everything changes nothing, and the tree-moved check below
  # would halt the run as if it had stalled. DONE says the work is complete;
  # the token must stand alone so a handoff that merely mentions the word in
  # prose does not end the run.
  # DONE is the one claim in this loop that a session makes about its own work
  # and nothing checks. It is also the claim that lands at the exact moment the
  # reviewer's findings are about a commit nobody will read again: the session
  # declares the work complete, the reviewer reads that last commit, finds
  # something, and the run exits reporting success with the findings sitting
  # unread in the logs directory. So DONE ends the run only when nothing is
  # outstanding; otherwise it goes back for another session, which is the whole
  # point of having a reader that is not the writer.
  if head -n 1 "$HANDOFF_PATH" | grep -qE '^DONE([[:space:]:]|$)'; then
    if [ -z "$PENDING_FINDINGS" ]; then
      printf 'stopping: the handoff says the work is complete.\n  %s\n' "$(head -n 1 "$HANDOFF_PATH")"
      # The file is a spent worker prompt now, and it is gitignored, so leaving
      # it means every later tree check reports clean with a stale prompt
      # sitting there telling the next reader to continue a run that ended.
      # Measured: one run finished at 22:16 and its handoff was still saying
      # "DONE - S3 is deployed" three commits later. Only this exit removes it;
      # a BLOCKED or failed run leaves the file because it IS the message the
      # person now has to read.
      rm -f "$HANDOFF_PATH"
      exit 0
    fi
    # A session that keeps declaring victory against a reviewer that keeps
    # disagreeing is a standoff, and an unbounded loop ends it only by spending
    # until the account runs out.
    if [ "$DONE_OVERRIDES" -ge "$MAX_DONE_OVERRIDES" ]; then
      printf 'stopping: the work has said it is finished %s times running and the reviewer\n' \
        "$((DONE_OVERRIDES + 1))"
      printf 'still disagrees. This needs a person: read the findings in %s and\n' "$LOGS"
      printf 'decide which of them is right.\n'
      exit 1
    fi
    DONE_OVERRIDES=$((DONE_OVERRIDES + 1))
    printf '  the handoff says the work is complete, but the reviewer found something in\n'
    printf '  the last commit. Sending it back rather than stopping (%s of %s).\n' \
      "$DONE_OVERRIDES" "$MAX_DONE_OVERRIDES"
  fi

  # After BLOCKED and DONE on purpose: those are statements a session made
  # about its own work, and they outrank a count read off the reviewer.
  if [ "$LATCH_COUNT" -ge "$MAX_SAME_FILE_FINDINGS" ]; then
    printf 'stopping: the last %s reviews all found something in %s.\n' \
      "$LATCH_COUNT" "$LATCHED_PATHS"
    printf 'the reviewer and the sessions are circling one file rather than settling it,\n'
    printf 'and each finding it returns becomes the next session\047s first job. This needs a\n'
    printf 'person: read the findings in %s and decide whether that file still matters.\n' "$LOGS"
    exit 1
  fi

  DIRTY="$(uncommitted_work)"
  if [ -n "$DIRTY" ]; then
    printf 'stopping: the working tree is dirty, so the last session did not finish cleanly.\n'
    printf '%s\n' "$DIRTY"
    exit 1
  fi

  HEAD_BEFORE="$(git -C "$REPO" rev-parse HEAD)"
  # What proves a session did something is the code, not the commit id. A session
  # may amend the unfinished commit its predecessor left, and an amend that
  # touches no file still yields a new commit id as soon as it lands a second
  # later than the commit it replaces — measured. Comparing ids would read that
  # rewrite as progress and start another session on the same code, forever.
  TREE_BEFORE="$(git -C "$REPO" rev-parse 'HEAD^{tree}')"
  WATCHED_TREES_BEFORE="$(watched_trees)"
  WATCHED_HEADS_BEFORE=()
  for dir in ${WATCHED[@]+"${WATCHED[@]}"}; do
    WATCHED_HEADS_BEFORE+=("$(git -C "$dir" rev-parse HEAD)")
  done
  BOARD_BEFORE="$(board_state)"
  # The record the handoff named going in, so that a session cannot count as
  # progress by naming a fresh record of its own.
  WALK_PATH="$(walk_path)"
  WALK_BEFORE="$([ -z "$WALK_PATH" ] || cksum 2>/dev/null < "$WALK_PATH" || true)"
  HANDOFF_BEFORE="$(cksum < "$HANDOFF_PATH")"
  TICKED_BEFORE="$(ticked_lines)"

  set -- -p "$PENDING_FINDINGS$(cat "$HANDOFF_PATH")$(protocol)"
  set -- "$@" --output-format json
  set -- "$@" --permission-mode "$PERMISSION_MODE"
  # No worker has used Artifact or a claude.ai connector, and together their
  # definitions cost a headless session about 18,000 context before it reads
  # the handoff. ENABLE_CLAUDEAI_MCP_SERVERS=false below drops the connectors
  # and keeps the operator's own MCP servers. A worker clicked a mailto link
  # in the operator's own Chrome, which opened a real message in their mail
  # app, so the mail, chat, and calendar connectors are blocked by name even
  # where the variable has dropped them.
  set -- "$@" --disallowed-tools Artifact \
    mcp__claude_ai_Gmail mcp__claude_ai_Slack mcp__claude_ai_Google_Calendar
  [ -n "$MODEL" ] && set -- "$@" --model "$MODEL"

  if [ "$DRY_RUN" -eq 1 ]; then
    shift 2
    printf 'would run: ENABLE_CLAUDEAI_MCP_SERVERS=false claude -p <%s bytes of handoff> %s\n' \
      "$(wc -c < "$HANDOFF_PATH" | tr -d ' ')" "$*"
    exit 0
  fi

  # Measured on 2026-09-12: the run stopped at 21:17 on a limit that reset at
  # 22:20, and nobody relaunched it until 23:16. One hour was the limit and the
  # second was the stop, and the second is the one a driver exists to remove.
  WAITED=0
  while :; do
    RUN_STAMP="$(date -u +%Y%m%dT%H%M%S)"
    RUN_LOG="$LOGS/run-$RUN_STAMP-$i.json"
    STATUS=0
    ( cd "$REPO" && ENABLE_CLAUDEAI_MCP_SERVERS=false claude "$@" ) > "$RUN_LOG" || STATUS=$?

    LIMIT=0
    RESET_IN="$(seconds_until_reset "$RUN_LOG")" || LIMIT=$?
    case "$LIMIT" in
      1) break ;;
      0) if [ "$WAITED" -eq 0 ]; then
           WAITED=1
           wait_out_limit "the session" "$RESET_IN"
           continue
         fi
         printf 'stopping: the session hit the usage limit again after waiting it out once. See %s\n' "$RUN_LOG"
         exit 1 ;;
      *) printf 'stopping: the session hit the usage limit and this cannot tell when it resets.\n'
         printf '  the limit says: %s\n  relaunch after that. See %s\n' "$RESET_IN" "$RUN_LOG"
         exit 1 ;;
    esac
  done

  if [ "$STATUS" -ne 0 ]; then
    printf 'stopping: claude exited %s. See %s\n' "$STATUS" "$RUN_LOG"
    exit "$STATUS"
  fi

  # claude exits 0 even when it stopped early, so the shell's exit code alone
  # cannot tell a finished session from a cut one. The summary says which.
  SUMMARY_STATUS=0
  python3 - "$RUN_LOG" <<'SUMMARY' || SUMMARY_STATUS=$?
import json, sys

DID_NOT_FINISH = 3
REPORTED_ERROR = 4

try:
    with open(sys.argv[1]) as fh:
        result = json.load(fh)
except Exception as exc:
    print("  (could not read the run summary: %s)" % exc)
    sys.exit(0)

reason = result.get("terminal_reason", "?")
print("  turns %s, %s" % (result.get("num_turns", "?"), reason))

# A denied tool does not stop a headless session, it just does not happen. A
# session that could not run the build still finishes, and says it is done.
denials = result.get("permission_denials") or []
if denials:
    print("  %d tool call(s) were denied, so this session worked without them:"
          % len(denials))
    for name in sorted({d.get("tool_name", "?") for d in denials}):
        print("    %s x%d" % (name, sum(1 for d in denials if d.get("tool_name") == name)))

# Anything other than a clean finish means the session stopped where it did not
# choose to. Naming the reason rather than listing the ones known today means a
# reason this script has never seen still halts the loop.
if reason not in ("?", "completed"):
    sys.exit(DID_NOT_FINISH)
if result.get("is_error"):
    sys.exit(REPORTED_ERROR)
SUMMARY

  case "$SUMMARY_STATUS" in
    0) ;;
    3) printf 'stopping: the session did not finish — see the reason above.\n'
       printf 'look at what it left behind before running another.\n'
       exit 1 ;;
    4) printf 'stopping: the session reported an error. See %s\n' "$RUN_LOG"
       exit 1 ;;
    *) printf 'stopping: could not tell how the session ended. See %s\n' "$RUN_LOG"
       exit 1 ;;
  esac

  TREE_AFTER="$(git -C "$REPO" rev-parse 'HEAD^{tree}')"
  if [ "$TREE_BEFORE" = "$TREE_AFTER" ] \
     && [ "$WATCHED_TREES_BEFORE" = "$(watched_trees)" ]; then
    stop_if_blocked
    # Moving a card is progress: it is how a session sends a card back to build.
    # There is no new commit for the reviewer to read, so the next session runs
    # straight away and inherits whatever findings this one did not act on.
    if [ "$BOARD_BEFORE" != "$(board_state)" ]; then
      HANDOFF_ONLY_RUNS=0
      printf '  the session committed nothing but moved cards on the board; carrying on.\n'
      continue
    fi
    if [ -n "$WALK_PATH" ] && [ "$WALK_BEFORE" != "$(cksum 2>/dev/null < "$WALK_PATH")" ]; then
      HANDOFF_ONLY_RUNS=0
      printf '  the session committed nothing but added to the walk record; carrying on.\n'
      continue
    fi
    # A pass that reads pages and finds nothing to fix commits nothing; the
    # pages it ticks off in the handoff are its progress.
    if [ "$(ticked_lines)" -gt "$TICKED_BEFORE" ]; then
      HANDOFF_ONLY_RUNS=0
      printf '  the session committed nothing but ticked off more of the handoff; carrying on.\n'
      continue
    fi
    # A finding written into the handoff is progress too: a session out of room
    # records it for the next one to fix. Two such sessions in a row are not,
    # and neither is one that left work uncommitted.
    LEFTOVER="$(uncommitted_work)"
    if [ "$HANDOFF_BEFORE" = "$(cksum < "$HANDOFF_PATH")" ]; then
      printf 'stopping: the session changed nothing, so the next one would start from the same place.\n'
    elif [ -n "$LEFTOVER" ]; then
      printf 'stopping: the session rewrote the handoff but committed nothing.\n'
    elif head -n 1 "$HANDOFF_PATH" | grep -qE '^DONE([[:space:]:]|$)'; then
      # A clean pass finishes with nothing to commit. The DONE check at the top
      # of the loop decides whether it ends the run.
      continue
    elif [ "$HANDOFF_ONLY_RUNS" -eq 0 ]; then
      HANDOFF_ONLY_RUNS=1
      printf '  the session committed nothing but rewrote the handoff; carrying on.\n'
      continue
    else
      printf 'stopping: two sessions in a row committed nothing and only rewrote the handoff, so the next one would start from the same place.\n'
    fi
    if [ -n "$LEFTOVER" ]; then
      printf 'it also left work uncommitted, which needs a person before anything else runs:\n%s\n' "$LEFTOVER"
    fi
    exit 1
  fi
  HANDOFF_ONLY_RUNS=0
  # "now at" rather than "committed": a session that amended the unfinished
  # commit it was handed did not add one, and the count is of commits that are
  # not in what it started from, which is right either way.
  HEAD_AFTER="$(git -C "$REPO" rev-parse HEAD)"
  COMMITS="$(git -C "$REPO" rev-list --count "$HEAD_BEFORE".."$HEAD_AFTER")"
  printf '  now at %s (%s new since the session started)\n' \
    "$(git -C "$REPO" log --oneline -1)" "$COMMITS commit(s)"
  # A watched repository's commits count in the iteration record too, because
  # session_budget.py divides a day's cost by the commits these records hold.
  MOVED=()
  for n in ${WATCHED[@]+"${!WATCHED[@]}"}; do
    [ "${WATCHED_HEADS_BEFORE[$n]}" = "$(git -C "${WATCHED[$n]}" rev-parse HEAD)" ] && continue
    MOVED+=("${WATCHED[$n]}" "${WATCHED_HEADS_BEFORE[$n]}")
    MOVED_COMMITS="$(git -C "${WATCHED[$n]}" rev-list --count "${WATCHED_HEADS_BEFORE[$n]}"..HEAD)"
    printf '  %s now at %s (%s new)\n' "${WATCHED[$n]}" \
      "$(git -C "${WATCHED[$n]}" log --oneline -1)" "$MOVED_COMMITS commit(s)"
    COMMITS=$(( COMMITS + MOVED_COMMITS ))
  done

  # The ids rather than the clock: an amend leaves the commit it replaced
  # unreachable, so reading `git log` by time credits the work to whichever
  # session amended it. Measured on a repo-b run whose pre-amend commit
  # is reachable from no branch.
  ITER_HEAD_BEFORE="$HEAD_BEFORE" ITER_HEAD_AFTER="$HEAD_AFTER" \
  ITER_COMMITS="$COMMITS" ITER_FINDINGS_IN="$FINDINGS_IN" \
    python3 - > "$LOGS/iter-$RUN_STAMP-$i.json" <<'RECORD' \
      || die "could not write the iteration record for iteration $i"
import json, os, sys

json.dump({
    "head_before": os.environ["ITER_HEAD_BEFORE"],
    "head_after": os.environ["ITER_HEAD_AFTER"],
    "commits": int(os.environ["ITER_COMMITS"]),
    "findings_in": os.path.basename(os.environ["ITER_FINDINGS_IN"]) or None,
}, sys.stdout, indent=2)
sys.stdout.write("\n")
RECORD

  # A second reader, on the diff that session just made. It runs here rather
  # than inside the session for two reasons that point the same way: a session
  # reads its own diff for what it meant to write, and it would be reading at
  # the fullest and most expensive part of its context.
  #
  # It does NOT inherit $PERMISSION_MODE, because the builder needs
  # bypassPermissions to commit unattended and a reader needs no such thing.
  #
  # The prompt decides what the reader may run, not a pattern. An
  # allowlist of command names cannot span languages — the same reviewer needs
  # `mix test` in one repository and `go test` in the next — and the matcher
  # refuses forms nobody would predict: measured, `Bash(git :*)` denied
  # `git -C <repo> log --oneline -1` while `Bash(git:*)` ran it, the space
  # being the whole difference. The narrow list cost a real run 13 refusals
  # over 104 reviewer turns, `npm test` among them, and left the reviewer
  # reasoning about a suite it could not execute.
  #
  # So `Bash` is allowed whole and the prompt carries the boundary. Two things
  # are worth knowing before trusting that. Denying Edit and Write does not
  # close the shell route: measured, a reader under exactly these flags wrote a
  # file with `echo > path` and no denial was recorded. And the backstop is the
  # dirty-tree gate at the top of the next iteration, which halts the run and
  # prints the paths if a reader leaves anything behind in the repository — one
  # iteration late, but loud.
  PENDING_FINDINGS=""
  FINDINGS_IN=""
  # A session that only fixed the wording a finding named needs no second
  # read: reviewing words hands the next session the next wording finding.
  PROSE_RANGES=("$REPO" "$HEAD_BEFORE..HEAD")
  for ((m = 0; m < ${#MOVED[@]}; m += 2)); do
    PROSE_RANGES+=("${MOVED[$m]}" "${MOVED[$((m + 1))]}..HEAD")
  done
  if [ "$EVAL" -eq 1 ] && changes_only_prose "${PROSE_RANGES[@]}"; then
    printf '  the session changed only comments and documents, so the reviewer did not read it\n'
  elif [ "$EVAL" -eq 1 ]; then
    # stdin is closed explicitly. Measured without it: "no stdin data received
    # in 3s, proceeding without it" on every iteration — three seconds of stall
    # each time, and a hang rather than a stall if the driver's own stdin is a
    # pipe that nobody closes.
    WAITED=0
    while :; do
      EVAL_STAMP="$(date -u +%Y%m%dT%H%M%S)"
      EVAL_LOG="$LOGS/eval-$EVAL_STAMP-$i.json"
      EVAL_STREAM="$LOGS/eval-$EVAL_STAMP-$i.jsonl"
      EVAL_STATUS=0
      # stream-json prints a result for every turn. A background command the
      # reviewer started wakes it for another turn, and json would print only
      # that last turn, not the one with the findings.
      (
        cd "$REPO" && ENABLE_CLAUDEAI_MCP_SERVERS=false claude \
          -p "$(eval_prompt "$HEAD_BEFORE..HEAD" ${MOVED[@]+"${MOVED[@]}"})" \
          --output-format stream-json \
          --verbose \
          --permission-mode dontAsk \
          --allowed-tools Bash Read Grep Glob \
          --disallowed-tools Edit Write NotebookEdit Artifact \
          --model "$EVAL_MODEL" \
          --effort "$EVAL_EFFORT" \
          < /dev/null
      ) > "$EVAL_STREAM" || EVAL_STATUS=$?
      python3 - "$EVAL_STREAM" "$EVAL_LOG" <<'LASTRESULT'
import json, sys

last = {}
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if isinstance(event, dict) and event.get("type") == "result":
        last = event
with open(sys.argv[2], "w") as fh:
    json.dump(last, fh)
LASTRESULT

      # A limit the reviewer hit is one the next session would hit too, so the
      # wait happens here rather than at the start of a session run into a wall.
      LIMIT=0
      RESET_IN="$(seconds_until_reset "$EVAL_LOG")" || LIMIT=$?
      if [ "$LIMIT" -eq 0 ] && [ "$WAITED" -eq 0 ]; then
        WAITED=1
        wait_out_limit "the reviewer" "$RESET_IN"
        continue
      fi
      break
    done

    # A reviewer that fell over is not a reason to stop building. Say so and
    # carry on: the alternative is that one flaky read halts a run that is
    # otherwise healthy, and the commits it would have read are still in git
    # for the next one to reach.
    if [ "$EVAL_STATUS" -ne 0 ]; then
      printf '  the reviewer exited %s, so this iteration went unread. See %s\n' \
        "$EVAL_STATUS" "$EVAL_STREAM"
    else
      FINDINGS_FILE="$LOGS/findings-$(date -u +%Y%m%dT%H%M%S)-$i.md"
      # The answer comes back on stdout and the findings go to a file python
      # opens itself. Splitting them across stdout and stderr instead would put
      # a redirect after a heredoc terminator, which is a shape that parses but
      # does not do what it reads like — measured: the file was written and the
      # findings never reached the next prompt.
      ANSWER="$(python3 - "$EVAL_STREAM" "$FINDINGS_FILE" <<'ANSWER'
import json, sys

texts = []
try:
    for line in open(sys.argv[1]):
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if isinstance(event, dict) and event.get("type") == "result":
            texts.append((event.get("result") or "").strip())
except OSError:
    pass
if not texts:
    print("UNREADABLE")
    sys.exit(0)

# A later turn only remarks on a background command, so the answer is the last
# result that carries a PASS or FAIL line, and the last result when none does.
def has_verdict(text):
    return any(line.strip() in ("PASS", "FAIL") for line in text.split("\n"))
text = next((t for t in reversed(texts) if has_verdict(t)), texts[-1])

# The contract asks for PASS or FAIL alone on the first line, and a model that
# writes one sentence of preamble first still answered — measured: a real run
# returned "No callers exist yet. I can reason about the slice arithmetic
# directly without needing to execute it." and then FAIL and its findings.
# Requiring line one would have thrown that away, so the answer is the first
# line that is exactly PASS or FAIL and the findings are what follows it.
# Matching a bare line rather than a substring keeps a finding that discusses a
# failing test from being read as the answer.
answer, body = "UNCLEAR", text
lines = text.split("\n")
for n, line in enumerate(lines):
    if line.strip() in ("PASS", "FAIL"):
        answer = line.strip()
        body = "\n".join(lines[n + 1:]).strip()
        break

if answer == "PASS":
    print("PASS")
    sys.exit(0)
with open(sys.argv[2], "w") as fh:
    fh.write(body + "\n")
print(answer)
ANSWER
)"

      case "$ANSWER" in
        PASS)
          LATCHED_PATHS=""
          LATCH_COUNT=0
          printf '  the reviewer read it and found nothing\n' ;;
        FAIL|UNCLEAR)
          if [ "$ANSWER" = UNCLEAR ]; then
            printf '  the reviewer did not answer PASS or FAIL; passing on what it said. See %s\n' \
              "$FINDINGS_FILE"
          else
            printf '  the reviewer found something. See %s\n' "$FINDINGS_FILE"
          fi
          # The contract asks each finding to begin with the file and line it
          # is about; one that does not is not counted rather than guessed at.
          # Python holds the comparison as well as the parsing, so what a model
          # wrote before a colon never reaches the shell as a word: split
          # unquoted, a finding path carrying a `*` would be expanded against
          # whatever directory the loop is standing in. Measured before this
          # was written: the count reset every round and the run never stopped.
          LATCH_STATE="$(python3 - "$FINDINGS_FILE" "$LATCHED_PATHS" "$LATCH_COUNT" <<'LATCH'
import re, sys

named = []
for line in open(sys.argv[1]):
    found = re.match(r"\s*(?:[-*]\s*)?(\S+?):\d", line)
    if found and found.group(1) not in named:
        named.append(found.group(1))

held, count = sys.argv[2].split(), int(sys.argv[3])
still = [path for path in held if path in named] if count else []
if still:
    count += 1
elif named:
    still, count = named, 1
else:
    still, count = [], 0
print(count, " ".join(still))
LATCH
)"
          LATCH_COUNT="${LATCH_STATE%% *}"
          LATCHED_PATHS="${LATCH_STATE#* }"

          FINDINGS_IN="$FINDINGS_FILE"
          # In front of the handoff, not after it: this is about the commit that
          # is already in, and it is the first thing the next session should do.
          PENDING_FINDINGS="A second session read the diff you were handed and
found the following in it. These are about the commit that is already in, not
about new work. Deal with them first, then carry on with the handoff below.

Each one is a proposal, not an order. It was written by a reader that got the
diff and nothing else, so it cannot tell whether the code it names still
matters. Check what executes that code. If nothing reaches it any more — a
one-shot tool whose job is finished, a branch no caller takes, a guarantee the
repository already makes — write the finding into the handoff with one line
saying why you are leaving it, and carry on with the work. That is not DONE and
it is not a blocked handoff.

Apply quick-review's \"Real-input gate\" to each one: if nobody produces the
input that triggers it, write it into the handoff as a Note and carry on.

Fix each one you act on the way you build any change: through tdd-cycle, so its
reviews run before the commit. A fix that changes only what a screen shows skips
the test, as tdd-cycle's \"A screen-only card skips the test\" says, and still
gets the reviews.

Each finding names one place, never the whole problem. Before you fix it, do
what tdd-cycle's \"A review finding is one place\" says: reproduce it, name the
mechanism, grep for every other place the mechanism occurs, and fix or rule out
each hit in the same commit. A list of other places on the finding's line is the
reviewer's guess; run your own grep.

$(cat "$FINDINGS_FILE")

--- end of what the reviewer found; your handoff follows ---

" ;;
        *)
          printf '  could not read the answer from the reviewer. See %s\n' "$EVAL_STREAM" ;;
      esac
    fi
  fi
done
