---
name: build-cycle
description: Drives the probe → build → check → demo cycle that turns a card into working code — lists the places where the new code meets old code, runs the old code there and records what it does now, probes unfamiliar boundaries, makes the minimal change, writes property tests where the code has a law to check (parsing, round trips, math, a fast version against a simple one), and refactors structure only (rule-of-three, Open-Closed for additions across files). Says which tests a change owes. Use when writing, fixing, or implementing code, when told to continue implementing or build the next card, when asked to probe before building, when deciding whether a change needs a test, and when writing a property test or a regression test. Reads `bd ready` to name the card each cycle builds, and after the commit moves it to demoable with a note carrying what the code does, each criterion clause marked met or not met, the meeting points, and the commit id — closing it belongs to demo-task, once somebody has watched it work.
---

## Purpose

1. Use this skill to build one card at a time: probe, build, check every clause, and hand the slice to its demo.

## Companion skill — load first, every language

1. Load `writing-code` before the first edit: this skill drives the loop, and `writing-code` governs how the code and tests get written and which language skill applies.
2. For Elixir, let `writing-code` route on to `elixir-development` (pipe-style Ecto, schema `changeset/2` over `Ecto.Changeset.change/2`, test hygiene, `capture_log`, `Mock` requiring `async: false`).
3. Expect `writing-code` and `elixir-development` to load anywhere; the TypeScript skills and `elixir-migrations` live in a single project and will not load elsewhere.

## Execution Setup

1. Before running any `mix` commands, load the direnv environment (per `elixir-development`):
```bash
cd /path/to/project
eval "$(direnv export bash)"
mix run path/to/probe.exs
```

## Which tests a change owes

1. **Property tests**, written during the build, where the code has one of the shapes step 2 lists.
2. **Regression tests at the meeting points**, written after the operator accepts the demo, as `demo-task` Section 5 says.
3. Write no other test for the suite unless the operator asks for one.
4. Keep the tests the project already has, and run them when step 3, step 4d, and PR prep say.

## Build Cycle

### Before the cycle: name the card you are building

1. If the repository has a `.beads` directory, run `bd ready` and name the card this cycle will build: its id, its title, and the proof command in its acceptance criteria.
2. Run `bd show <id>` for its spec id, which names the design document holding the product rule behind it.
3. Run that proof command before you build and read what it shows now; you are reading which card is unblocked, not choosing what to build.
4. If `bd ready` returns nothing while open cards exist, name the blocker holding them and stop rather than picking one anyway.
5. If no ready card covers the change you were asked for, edit nothing: say in one line that no card covers it, and hand the work to `spec-task`, both when the operator names the change directly and when it fixes something broken in a deployment.
6. Make one exception: for a fault the current slice made that its own demo found, `demo-task` sends it back here with no card, so name the demo finding in place of the card and build the fix.
7. If there is no `.beads` directory, say so in one line and carry on.

### Make the minimal change

1. Make the minimal change the card needs, in the places its criteria name, and modify as few lines as possible while meeting every criterion.
2. Add error handling, guards, documentation, type annotations, refactoring, or a new setting only where the card or this skill's own steps call for one.
3. If you notice work outside the card worth doing, write it in the card note or the handoff and leave the code as it is.

### A screen-only card skips the test

1. Treat a card as screen-only when its change alters only what a screen shows: markup, styles, wording, or images.
2. Treat a change that also reaches what the app stores, what it computes, or which route or permission serves a page as not screen-only.
3. For a screen-only card, write no test, at the meeting points included: build the change, open the screen and look at it after every edit (`writing-code` step 0), then run step 4's clause check and 4c.
4. If the change edits a component or a stylesheet that other screens use, list those screens as meeting points, so the demo walks them.
5. If the card only changes fixed text a person reads, apply the card's wording, run its read check until it prints what the card expects, and commit, all in one pass, with no probe.

### 0. Probe before you build

**List the meeting points.**

1. List each place where the new code will meet old code: each existing function it calls or changes, all stored data that both read or write, and each screen, job, or report that reads the result.
2. Build the list from the greps in `writing-code` "Before the edit: trace its reach", and name the old feature a person would recognize behind each one.
3. Before the first edit, run the old code at each meeting point, and record the command or the steps you used and what it did.
4. If you cannot run the old code at a meeting point, write `UNPROBED` with the reason beside it.
5. Put the list and the records in the card note, or in the handoff's task list where the repository has no bd.
6. If the build reaches old code the list lacks, add it, and run the old version from the commit before the change to record what it did.
7. If the change meets no old code, say so in one line in the same place.

**Probe the boundaries.**

1. Identify the boundaries the change will touch: external APIs, database schemas, libraries you haven't used in this session, and framework conventions you're uncertain about.
2. For each, write a throwaway probe and paste its actual output into the conversation.
3. **Project probe mechanics.** If `project-probe` appears in the available skills, load it before writing the probe. If nothing is listed, run the probe by hand and say in one line that the project supplies no probe helper.
4. Make a probe one-shot: a curl, a SQL query, an IEx snippet, or a small script that confirms the shape of the boundary.
5. Cite the probe's output as a REF, and build against that observation.
6. Count as a probe only something that **ran on this machine in the last few minutes and produced output in the chat**, never "the docs say", "I've used this before", or "based on the schema file", under the global Evidence Format's rule that design docs describe intent.
7. Exempt new pure internal logic from the boundary probe; old code at a meeting point is never exempt.
8. Treat code you own that reads data a boundary produced, such as a model's reply, an uploaded file, or a third-party payload, as a boundary, and probe a real sample of that data before you build.
9. If fetching a fresh sample costs money, read one the app already stored from a fictional file, and if none exists, say so in the card note.
10. Read [references/probing.md](references/probing.md) for detail and exemptions.

**A review finding is one place.**

1. If the change answers a review finding, reproduce the finding first, and treat the fix it suggests as a proposal.
2. Name in one sentence the mechanism that makes the named line wrong, write a grep that matches that mechanism, and run it over every file the fix reaches.
3. Fix every hit in the same commit, running each one's reproduction before and after the fix, or rule it out in one line saying why it cannot go wrong, and list each hit with its outcome in the card note or the commit body.
4. Before you fix a finding, apply `quick-review`'s "Real-input gate"; if nobody produces the input, record the finding as a Note in the card note or the handoff and leave the code.
5. If the finding is a document, comment, commit message, or test name that says something the code does not do, then list every behavior the reviewed range changed, read every document section, comment, and test name that describes each one, and fix all that are false in the same commit.
6. Before you commit, do the same for the behaviors your own fix changes, because each fix's unswept statement is the next review's finding.

### 1. Build the change

1. Write the minimum code that makes the card's criteria true against what the probes showed, with no extra features or abstractions.
2. Run the changed code after each edit, and read what it does: the probe again, the proof command, or the screen itself (`writing-code` step 0).
3. Run each new error branch and each external call's failure once, and read what the caller gets back.
4. Where code computes a value from comparisons, guards, or constants, run it at each boundary and one step either side.

### 2. Write property tests where the code has a law to check

1. Write a property test when the code has one of these shapes:
   - an invariant that holds for every input, such as a total that equals the sum of its parts
   - a round trip, such as parse and format, or encode and decode
   - an operation and its inverse, such as apply and undo
   - a fast version that must agree with a simple one
   - a mathematical law, such as an order that never changes the result
2. If the code has none of these shapes, write no property test.
3. State the property in one plain sentence, and name the spec line, the published standard, or the mathematical law it comes from, before you write the test.
4. Generate the inputs that real callers send, and make the generator reach each boundary in the code and one step either side.
5. Use the project's property-testing library. If it has none, generate seeded inputs with its own test runner, print the seed on failure, and name in the card note the library that would replace this, adding no dependency.
6. **When a property fails, check the property against the spec before you change any code**: work out the failing input's right answer by hand, then fix whichever side is wrong.
7. Follow "Rules for any test you write" below.

### 3. Refactor (structure only)

1. Improve structure while behavior stays the same, and check it by running the related tests and the probes again.
2. **What does NOT happen here.** Do not collapse duplication, rename for readability, or audit comments: `writing-code` governs those as the code is written, and `quick-review` 5.5, 2.2, and 6.3 own what is left.
3. **(a) Dead code the change orphaned.** Remove now-unreachable branches, helpers the change left with no caller, and commented-out blocks it stranded.
4. **(b) Rule-of-three pass.** If this change just landed the **3rd** same-shape edit across files, such as dispatcher arms, schema fields, registry registrations, event subscribers, or dashboard tiles, consider lifting to a registry, behaviour, dispatch table, or extension point, but ONLY if you can name the next concrete feature that will land against it: a file path, ticket, or named feature.
5. If you can't name the follow-on, ship the lockstep edit and revisit when a 4th case shows up.
6. **(c) Hindsight Open-Closed (in retrospect, not speculative).** When (b) triggers and you have a named follow-on, prefer extension points where new cases **register themselves**, such as behaviours, registries, dispatch tables, or plug pipelines, over a `case`/`cond` that grows an arm per case.
7. **Count *modifications to existing files*, not total files touched.** Treat additions that require lockstep edits across existing files as the signal, and expect a new case to add about one line to an existing registration point and otherwise live in new files.
8. **Run the count. Do not estimate it.** Before declaring the change done:

  ```bash
  # uncommitted work
  git status --porcelain | awk '{c=substr($0,1,2); p=substr($0,4)} c=="??"{n++; new=new"\n    + "p; next} {m++; mod=mod"\n    ~ "p} END{printf "OCP count: %d new file(s), %d existing file(s) modified%s%s\n", n+0, m+0, new, mod}'

  # a commit that already landed
  git show --name-status --format='' <ref> | awk -F'\t' '$1=="A"{n++; new=new"\n    + "$2; next} $1=="M"{m++; mod=mod"\n    ~ "$2} END{printf "OCP count: %d new file(s), %d existing file(s) modified%s%s\n", n+0, m+0, new, mod}'
  ```

9. Drop generated paths from the count before reading it, such as lockfiles, `.uid` and `.import` sidecars, and anything a build step writes. Then act on the number:
   - **2 or fewer existing files modified.** Nothing to do.
   - **3 to 7.** Read the modified list, not just the count. If the same file shows up for the same reason on consecutive additions, that file is the dispatcher. Name it in the handoff even if you do not lift it now.
   - **8 or more.** Stop. Either name the extension point and lift, or write one line in the commit body saying why the lockstep edit is right this time.
10. Exempt a fix; the count governs a change that *adds* a case, a feature, or a variant.
11. Print the count when you report the change.
12. **(d) Run the related tests**, the existing ones that cover the code this change touches, under `time` or the runner's own timer, and leave the full suite for the end of the slice.
13. If an existing test fails, find out whether the card changes that behavior on purpose. If it does, correct the test's expected value; otherwise the change broke an old feature, so fix the code.
14. If the related tests take longer than 45 seconds, note their time, and write the note into the handoff if the session ends before the next run.
15. If their next run also takes longer than 45 seconds, tell the operator so they can plan a slice to speed it up; if it is under, drop the note.

### 4. Self-Review (mandatory before declaring done)

1. Before handing off or saying "complete", close these gates, and fix a failing gate in the loop.
2. Hand a decision to the user only when their answer changes the design or product behavior, such as which type, which name, or clear-vs-error; fix a failing gate yourself.
3. If you catch yourself writing "this is the user's call" or "doesn't block", treat it as a deferral and close the gate.
4. Add a guard, a validation, or a robustness fix only where the card names it, or where an input that a real caller or user sends triggers the case, judged as `quick-review`'s "Real-input gate" judges a finding.

**4a. Check every clause against what you built.**

1. Split each acceptance criterion into its clauses: each bound, count, quantifier, and condition ("ten or fewer", "every"), and each member of a list a condition names ("a draft or an archived record" is two clauses).
2. Before the card moves, mark each clause met or not met, with its evidence beside it: the output of a probe or a query, a capture of the screen, or a property test and the run that printed its result.
3. Make the evidence show the value the clause names, never only that the code ran.
4. Mark a partly met clause not met, keep a card with any clause not met `in_progress`, and name the clause in its note.
5. **If the data as it stands cannot meet a clause, build the data**: add records to the project's fictional data, or put existing fictional records into the state the clause needs and restore them afterwards.
6. Ask the operator only when no data you could make would meet the clause.
7. Run the old code at each meeting point again, and compare it with the record from step 0. Fix every difference the card does not ask for.

**4b. Scope.**

1. Implement exactly the ask, with no drive-by refactors, no speculative abstractions, and no unrelated cleanup.
2. Revert any file in `git diff --stat` that the change does not directly require.
3. Keep the line count proportional to the ask.

**4c. The hand-off, when the work came from a tracked issue.**

1. Skip this when nothing tracks the work, and say in one line that you did.
2. Commit first, with no card id anywhere in the message, as `git-commit` requires.
3. **Stage by path, never `git add -u`**, because moving the card writes `.beads/interactions.jsonl`.
4. In a git worktree, skip the next two rules; you are in one when `bd where` prints a directory outside the current checkout.
5. Outside one, unstage bd's own `.beads/issues.jsonl` from a code commit with `git restore --staged .beads/issues.jsonl`.
6. Run `bd export -o .beads/issues.jsonl` right before you stage it for a commit that carries card changes.
7. Then move the card, with a note carrying four things: what the code now does, the clause list with its evidence, the meeting points with what the old code did at each, and the commit.
8. Move nothing on a working tree that still holds the change. The order:

```
$ git commit -m "<what changed>"
$ bd update <id> --status demoable
$ bd note <id> "Board.can_move_down checks is_free(col, row+1) for every cell.
  Clause "every cell": probe printed false for a piece with one blocked cell.
  Meeting point: the hard drop calls can_move_down; before the change a piece
  dropped at column 4 landed on row 17, and it still does.
  Commit a1b2c3d."
```

9. **Built is not done, and this loop cannot say it is.** Move the card to `demoable`, never closed; `demo-task` closes it once the operator has watched it work.
10. If `bd update --status demoable` is rejected, say in one line that the project has not registered the status, close the card with `bd close --reason` carrying the same four things, and carry on.
11. Leave the registering command, `bd config set status.custom "demoable:wip"`, to the project.
12. Never move a card with no commit behind it.
13. Run no `quick-review` and no `security-review` here unless the operator asks for one; `pr-create-task` runs both over the whole branch.

**4d. The slice, when the card you just moved was its last.**

1. Run `bd ready` and `bd list --label slice:S<n> --status open`.
2. If there is no `.beads` and the tasks live in the handoff, read its task list instead; every task done is the same empty lane.
3. When the slice's lane comes back empty, run the full suite under `time` or the runner's own timer, on a warm run, compile and setup included, and record its counts and `git rev-parse HEAD^{tree}` in the card note or the handoff.
4. If a test fails, handle it as step 3 says, then run the suite again.
5. If the full suite takes longer than 2.5 minutes, note its time, and write the note into the handoff so the next slice's run can read it.
6. If the next run of the full suite also takes longer than 2.5 minutes, tell the operator so they can plan a slice to speed it up; if it is under, drop the note.
7. Then **the slice is built and this loop is over — hand to `demo-task`.**
8. Say in one line that the slice is built, then **invoke `demo-task` in that same turn**, without ending the turn first.
9. Do not specify the next slice, and do not summarize the slice in place of the demo.

### 5. Repeat

1. **A turn that names its own next step takes it, in the same turn**, such as the next card, the probe before it, or the section still to write.
2. If the next step needs the operator, such as an approval or a question only they can answer, put the ask last and say what to do.

## Rules for any test you write

These hold for a property test, a meeting-point test, and a test the operator asked for.

**What to test.**

1. **At a meeting point, run the real old code and the real new code together**, and mock neither side. Replace only an outside service that costs money or that the test cannot reach.
2. Assert what the old feature did before the change, from step 0's record, and what the accepted demo showed.
3. **Name the interface before the test file exists**: say which public function or module the assertion will be written against.
4. **Test what the audience sees, at the level of the feature, never a single module**, except for a property, which goes against the function that has the law.
5. **Give each behavior one test, at the lowest level that can observe it.** Before you write a test, find the one that already proves this behavior, and add your case there or write nothing.
6. **Write no test for anything static**, such as a constant, a setting, configuration, markup, a list's members, or fixed text a person or a program reads, and no test that asserts only that a thing exists; `spec-task` proves a constant by reading it.
7. **Write no test for a migration, its up file or its down file.** Check it by hand exactly once, as `writing-code`'s PostgreSQL reference says, and never add it to the suite.
8. **Never assert that something nobody computes is absent**, such as a column, a field, a piece of markup, or a log line, even when the absence guards privacy or security. Two tests are exceptions: a test that creates the thing, deletes it, and asserts it is gone, and a test that asserts a function or a request returned exactly an empty or null value, such as `[]` or `null`. Everywhere else, assert the whole value that is there, such as the exact list of rows returned or the refusal a request gets.

**What to assert.**

1. **Work out every expected value without the code under test**: by hand, from a simpler model written in the test, from step 0's record, or from a law the result must obey. Never call the module, or anything it exports, to produce the expected side of an assertion, except as the other half of a round trip.
2. **Assert only what the test's title names**, and put an assertion about another step's output in that step's test.
3. **Assert what a person reads or what the system stores, never the markup around it.** If a state shows only through styling, add a stable attribute to the markup (`data-state="done"`) and assert that.
4. **If a behavior shows only in output text, assert the value that proves it**, such as a count, a name, or a state, and never the wording around that value.
5. **Pin no output the code derives from another source**, such as a literal generated from a schema, a validator, or a table.
6. **Vary one thing per example**, and give a new input variant its own case.
7. **No conditional assertions, and no skipped tests.** When the test controls its data, assert on that data every time it runs, never inside `if result:` or `if rows:`. If it does not control its data yet, give it a setup step that does. If a test is marked skip, delete it.

**Before you keep it.**

1. **See each kept test fail once**: break the code it covers, run the test, read that it fails for the reason its title gives, then restore the code from a copy and run it again.
2. **Aim for each example to finish in 100 ms or less**, and never sleep in a test: wait on the condition itself, or control the clock. Treat every time budget in this skill as a flag for speed work, and keep a test that proves the behavior even when it runs over.
3. **Write no benchmark into the suite**: no performance, load, stress, speed, or memory test, unless the operator asks for one to stay. Put such a measurement in a script outside the suite, for a job that runs on a schedule and reports, and never let its result block a card.
4. If the operator complains that tests run slowly or that something uses too much memory, then write a throwaway measurement, report what it printed, and delete it.
5. **Fix every flaky test**, one that passes and fails on the same code, as soon as you see it: find its cause and fix that, in its own commit when this card did not cause it. Never re-run it until it passes, skip it, or quarantine it.
6. **If you read a CI run's duration and it took longer than 10 minutes, tell the operator**, with the run and its time, so they can plan a slice to speed it up.
7. **Write a throwaway test whenever it helps**, such as a browser test while you build or one that pins poorly tested code before you change it. Keep it out of the commit and delete it once it has done its job; the rules here do not bind it.

## After each task, read your own room

    $ python3 ~/.claude/skills/session-loop/scripts/session_budget.py --self

1. Run it each time a card or a handoff task passes its proof, and after every commit, before you start the next one.
2. If the reading is past the ceiling, hand off rather than starting the next card: write the handoff through `clear-task` and say you have, in the same turn, without asking permission first.
3. **On `finish the step you are on`, finish the card in hand, commit it, write the handoff through `clear-task` yourself, and stop.** Do not start the next card.
4. **On `keep going`, keep going**, and do not price the next card at what this whole session has cost.

## What NOT to Do

1. Don't edit old code before you have run it and recorded what it does.
2. Don't substitute "the docs say" or "I've seen this API before" for an actual probe.
3. Don't change code to satisfy a failing property before checking the property against the spec.
4. Don't write a meeting-point test before the operator accepts the demo.
5. Don't mock either side of a meeting point.
6. Don't collapse duplication or polish names in the refactor step.
7. Don't ship an "extension" that requires modifying N existing files in lockstep.
