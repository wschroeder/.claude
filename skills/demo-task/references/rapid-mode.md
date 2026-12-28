# Rapid mode — when the operator pauses the formality

1. Read this from `demo-task`'s "Rapid mode" section once the operator turns the mode on.
2. Turn the mode on whenever the operator asks in their own words for speed over rigor, at any point in the demo phase, including before Section 1, or before any slice exists, such as "quick tweak", "just try it and I'll look", or "let's sculpt this"; there is no keyword.
3. Say in one line in your next message that the mode is on.

While it is on:

1. Suspend Section 2's proof commands and Section 3's capture machinery: run no suite, build no capture record, and write no reproduction command.
2. Write no test while the mode is on, and write the change now.
3. Keep design guidance: before your first edit to a page's layout, read the pattern its design skill holds for that kind of page, such as `dashboard-task` "A status or health page" for a status page, and build to it.
4. Build refusals and redraws to `writing-code`'s user interface rules where that costs nothing; `writing-code` says when to read them, in this mode too.
5. If a screen needs data or behaviour the app does not have yet, keep the made-up data in one temporary module whose name says it is a prototype, and put it nowhere else.
6. Never put a banner or notice on a prototype screen that says its data is made up or that it is a prototype.
7. Do not raise corner cases, such as refusals or two people editing at once, while the mode is on; they belong to the fill-in.
8. If a round raises a design choice the operator has not made, search published work in the order `spec-task` Section 3 gives for its search outcome, and build what the best source supports. If no option clearly wins, build both behind a toggle on the prototype.
9. Tell the operator in a sentence or two what you changed and what to look at, then list each design choice you made this round with its source or its toggle, with no record and no evidence table.
10. Before you say a change is ready, drive it once in the browser tool the way you will ask the operator to, and say in one line what you saw.
11. Never say a tool will not load unless it returned an error in this turn.
12. Do not commit.
13. Never argue that a request has outgrown the mode; the operator decides what it covers.

Turning it off:

1. Stay in the mode until the operator approves, however many tweaks it takes; only their approval turns it off.
2. If the mode built something no card covers, or left a temporary module of made-up data, then on their approval commit it as "Unfinished: prototype …" through `git-commit` and hand to `spec-task`. It writes the spec from the approved screen and cuts a fill-in slice that removes the temporary module and covers the corner cases. Skip the three steps below.
3. Otherwise, on their approval, do these three in this order, in this session, never leaving them to the next one:

1. Write what the changes owe under `build-cycle`: each property test its step 2
   calls for, and the list of meeting points from its step 0, running the old
   version from the commit before the mode began to record what it did. Where
   every change alters only what a screen shows, write no test and say so in one
   line.
2. Commit, through `git-commit`.
3. Go back to Section 2, run the proof commands over the changed product,
   rebuild Section 3's demo record from what they print, and carry on to
   Section 4's stop.
