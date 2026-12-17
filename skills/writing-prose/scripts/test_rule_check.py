#!/usr/bin/env python3
"""Tests for rule_check.py. Run: python3 test_rule_check.py"""
import os, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import rule_check as rc

# rule: (sentences the check lists, sentences it leaves alone)
CASES = {
    "possessive": (["Read James' notes first.", "The users’ saved files leaked."],
                   ["It prints 'yes' : 'no' for the row.", "Read James’s notes first."]),
    "series-comma": (["Bring the plates, the cups and the forks.", "Pick red, green or blue."],
                     ["Bring the plates, the cups, and the forks.",
                      "When the train reaches the coast, it slows near a beach of white sand and stops beside the pier."]),
    "leading-clause": (["If the build fails on the second run the cache is stale."],
                       ["If the build fails on the second run, the cache is stale.", "Run it if it fails."]),
    "trailing-comma": (["Change the skill so it checks one rule at a time, with a script for each rule."],
                       ["Change the skill so it checks one rule at a time."]),
    "conjunction-comma": (["This column shows the number, or how many records it has.",
                           "It can only append, and never takes anything back.",
                           "The PR says changes requested, because that is the last review.",
                           "The build failed, since the lockfile changed.", "It is short, but it is wrong.",
                           "It ran, so it passed.", "Nobody asked, yet it shipped.", "It did not stop, nor did it warn."],
                          ["It can only append and never takes anything back.",
                           "Once the evidence is on the page, an unsupported claim has nowhere to sit.",
                           "A record, a document and a line item."]),
    "clause-comma": (["The build passed and the deploy failed.",
                      "The job retries only when the queue is full and the worker reports a timeout.",
                      "It stopped but it left a note.", "Run it again or this test fails.", "It ran so we shipped.",
                      "It was late yet they waited."],
                     ["Bring the plates and cups.", "It can only append and never takes anything back.",
                      "The job retries, and the worker reports a timeout.", "Grand and others reported it.",
                      "Salt and theory both mattered.", "Open the list and the first row."]),
    "instruction-pair": (["Open the tap and fill the cup.", "Then fill the kettle and start the stove.",
                          "Last, open the shed and take the rake.",
                          "After each leak you spot, fix the pipe or ask a plumber.",
                          "Leave the desk: open the drawer and search for the key."],
                         ["Open the tap, and fill the cup.", "Ask who baked it and whether it rose.",
                          "The baker found it and checked the shelf."]),
    "comma-splice": (["The build passed, it deployed at noon.", "Run the tests, then commit."],
                     ["When the kettle boils, it whistles loudly.",
                      "Starting Friday, June 4, we open an hour early.",
                      "If the soup is cold, I can heat it again."]),
    "dangling": (["Running the tests, the build failed."], ["The build failed."]),
    "passive": (["The bridge was painted in spring.", "The key was written to the log."],
                ["The worker closed the office."]),
    "negatives": (["It does not run when nothing changed."], ["It does not run."]),
    "needless": (["Note that the cache is stale.", "Here is the list."], ["The cache is stale.", "It runs just as fast."]),
    "dropped-that": (["Change the skill so it checks one rule.", "The page says it does.", "It means it has a bug.",
                      "Fix the total so the total matches."],
                     ["Taste the soup before you salt it.", "Show the rule.", "The worker said that it was done.",
                      "It failed, so the total is wrong."]),
    "abbreviation": (["Send the PR when CI passes."], ["Mail it when the paint dries."]),
    "symbols": (["Rationale: it is faster.", "Use one + two.", "Read the input/output pair.", "It costs more, plus it is slow."],
                ["Run ${at + 1}.", "It costs more.", "Open config/settings.json and scripts/report.py."]),
    "dates": (["It shipped on March 5, 2026.", "It shipped on 4 March 2026.", "It shipped on 3/5/2026."],
              ["It shipped on 2026-03-05.", "Wait 5 minutes."]),
    "courtroom": (["The verdict is that it works.", "We settled on the plan."], ["The test checked the plan."]),
    "condition-first": (["Run the tests if the build changed."], ["If the build changed, run the tests."]),
    "negated-subject": (["Nothing reports the error.", "No test covers it."], ["The parser raises no error."]),
    "vague-authority": (["By convention, tests go last.", "Best practice is to pin versions."], ["Pin the versions."]),
    "urgency-labels": (["This fix is critical.", "It is a strategic change."], ["Put the key in a file."]),
    "shorthand": (["It fails gracefully.", "It works out of the box."], ["It returns an empty list."]),
    "british": (["Check the colour of the button.", "We organised the files.", "The rows in grey are done.",
                 "Note the behaviour."],
                ["Promise to revise it otherwise.", "Our four hours of work."]),
}


def lines(rule, text):
    return [s for _, s in rc.candidates(rule, text)]


for rule, (listed, left) in CASES.items():
    for text in listed:
        assert lines(rule, text), (rule, "should list", text)
    for text in left:
        assert not lines(rule, text), (rule, "should leave", text, lines(rule, text))

assert set(CASES) == set(rc.RULES), set(rc.RULES) ^ set(CASES)

# every sentence on its own line and with its own line number, bullets included
found = rc.candidates("passive", "Intro line.\n\nIt was closed.\n- It was built.\n")
assert found == [(3, "It was closed."), (4, "It was built.")], found
# a sentence that starts partway through a paragraph or a wrapped bullet carries its own line
found = rc.candidates("passive", "Fine here. It was closed.\nIt was built.\n\n- One.\n  It was wrapped.\n")
assert found == [(1, "It was closed."), (2, "It was built."), (5, "It was wrapped.")], found

# the command line: one rule per run, file and line on each hit, a count last
with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as f:
    f.write("Fine.\n\nIt was closed.\n")
out = subprocess.run([sys.executable, os.path.join(HERE, "rule_check.py"), "passive", f.name],
                     capture_output=True, text=True)
assert out.returncode == 0, out
assert out.stdout.splitlines()[0] == "%s:3: It was closed." % f.name, out.stdout
assert out.stdout.splitlines()[-1].startswith("1 candidate(s) for passive"), out.stdout
bad = subprocess.run([sys.executable, os.path.join(HERE, "rule_check.py"), "nope", f.name],
                     capture_output=True, text=True)
assert bad.returncode == 2 and "unknown rule" in bad.stderr, bad
# a run that reads no file reports an error, never a count of zero
for args in (["passive"], ["passive", f.name + ".missing"]):
    run = subprocess.run([sys.executable, os.path.join(HERE, "rule_check.py")] + args, capture_output=True, text=True)
    assert run.returncode == 2 and "candidate" not in run.stdout and "Traceback" not in run.stderr, run
listing = subprocess.run([sys.executable, os.path.join(HERE, "rule_check.py"), "--list"],
                         capture_output=True, text=True)
assert len(listing.stdout.splitlines()) == len(rc.RULES), listing.stdout
os.unlink(f.name)
print("ok")
