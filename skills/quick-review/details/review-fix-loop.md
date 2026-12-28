# When the fix loop is finished

1. Apply these rules to decide when the loop in `quick-review`, "Re-review and the fix loop", is finished.
2. After applying a runtime fix, as `quick-review` "Re-review and the fix loop" defines it, run `quick-review` again, and `security-review` when `writing-code`'s list in "After the edit: use it now, review it in PR prep" says the diff needs one, before you call the loop complete.
3. Never count a green test suite or a clean linter as a review pass.
4. Say a review pass is complete only when both reviews ran against the current working tree with no edits since; otherwise say which edits landed after the last pass.
5. Skip both reviews for a diff with no executable change anywhere, only prose files (`*.md`, `*.txt`, `*.rst`) or comment-only hunks, and let a prose-only fix during the loop trigger no new review.

## Each new round

1. Treat the prior round's "triaged and dropped" list as context, never as precedent, and re-run all nine passes on every surface the current amend touched.
2. Never pass a "don't re-surface these" list into a reviewer's prompt; re-enumerate the angles and let the classify gate drop duplicates.
3. In a staged review, count as a full round the stages that [stages.md](stages.md) "After a fix" re-runs, and count a stage it keeps as run against the current tree.
4. Add these targeted re-checks for each fix to the full round:
- Test coverage for the fix, where `build-cycle` calls for a test
- Call-graph integration
- Adversarial: does the fix create a new failure mode?

## Break a back-and-forth

1. Before you fix a finding in a second or later round, check the earlier rounds' fix records for the same surface: the same lines, function, test, or sentence of a document.
2. If an earlier round of this loop already changed that surface, search published sources for which version is right, in `spec-task` Section 3's search order, and treat the surface as finished for this loop once the step below is done.
3. If a source decides it, make the surface match that source and cite the source with its link; if the search finds no guidance, record the finding as a Note for the demo, naming both rounds and each source rank searched.
4. If a round's only Fix and Flag items are wording-or-test fixes, apply them once and end the loop without another round.
5. If a later round's finding has the same mechanism as an earlier round's at a different place, stop fixing places one at a time: fix the whole class as `build-cycle`'s "A review finding is one place" says.
