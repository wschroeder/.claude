#!/usr/bin/env python3
"""Tests for voice_stats.py. Run: python3 test_voice_stats.py"""
import os, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import voice_stats as vs


def main():
    # bare "not" is not the habit; "is not X. It is Y" is, and is counted below
    m = vs.measure("It has not run. The docs do not say.")
    assert m["sentences"] == 2, m
    assert m["not_uses"] == 100.0, m
    assert m["inversions"] == 0.0, m

    # the construction, counted by shape rather than by the word "not" --
    # a synonym rewrite must not slip the same habit past the gate
    for text in ("The test was wrong, not the code.",
                 "The test was wrong rather than the code.",
                 "Observe it instead of assuming it.",
                 "It is not slowness. It is invention.",
                 "Not the code but the test."):
        assert vs.measure(text)["inversions"] > 0, text

    # a Slack post: each bullet is a sentence, and so is the lead-in that ends
    # in a colon, and the marker is not a word
    m = vs.measure("Two steps got slower:\n* seed: 48s to 58s\n- app scan\n"
                   "• migrate scan\n1. build")
    assert m["sentences"] == 5, m
    assert m["median_words"] == 2, m
    m = vs.measure("* a bullet with no stop\n  wrapped onto two lines\n\nNext paragraph here.")
    assert m["sentences"] == 2, m
    m = vs.measure("## Heading\n\nBody.")
    assert m["sentences"] == 1, m

    m = vs.measure("It is pretty much done. Hopefully that works.")
    assert m["hedges"] == 100.0, m

    # sentence-initial capitals are not named specifics; mid-sentence ones are
    m = vs.measure("Bill asked Brandi about Bizinta.")
    assert m["named_specifics"] == 200.0, m
    m = vs.measure("The agent wrote a test.")
    assert m["named_specifics"] == 0.0, m
    # identifier-shaped tokens count too
    assert vs.measure("We load tdd-cycle first.")["named_specifics"] == 100.0

    long_one = "word " * 25
    m = vs.measure(long_one.strip() + ". Short.")
    assert m["long_sentences_pct"] == 50.0, m
    assert m["short_sentences_pct"] == 50.0, m

    m = vs.measure("A measurement nobody prints is a measurement nobody makes.")
    assert m["maxim_candidates"] == ["A measurement nobody prints is a measurement nobody makes."], m
    m = vs.measure("Run the count. Do not estimate it.")
    assert m["maxim_candidates"] == [], m

    # a clause that ends on what nobody did, in place of the actor who did it
    for text in ("A detail row drops out of the read, and nothing reports it.",
                 "The report was skipped, and nobody was told.",
                 "The line slipped past without a word.",
                 "It read 51 of 52 lines with nothing said.",
                 "A blank group would be counted without anyone being told.",
                 "Nothing warns the reviewer."):
        assert vs.measure(text)["silent_tails"] == [text], text
    for text in ("The parser skips the row and raises no error.",
                 "Nothing changed in the schema.",
                 "It reads the file, and nothing else."):
        assert vs.measure(text)["silent_tails"] == [], text

    # a verb that closes a question without naming the act that closed it
    for text in ("The estimate depends on things nobody has settled yet.",
                 "One question settles the first half.",
                 "It settled which reader goes next.",
                 "The open item was resolved.",
                 "Resolving it takes a call."):
        assert vs.measure(text)["closing_verbs"] == [text], text
    for text in ("The resolver returns the wrong value.",
                 "The settlement file arrives nightly.",
                 "Nobody has checked it yet."):
        assert vs.measure(text)["closing_verbs"] == [], text

    # a clause tacked on with ", and" that lands on an absence, read as a punchline
    for text in ("The list misses four systems, and three of the fourteen reach no item.",
                 "It ships today, and none of it is tested.",
                 "The job ran twice, and nobody saw the second run."):
        assert vs.measure(text)["punchlines"] == [text], text
    for text in ("Three of the fourteen reach no item.",
                 "It reads the file and writes no log.",
                 "The page loads, and the table shows every system.",
                 "The run finished, and the notes say why."):
        assert vs.measure(text)["punchlines"] == [], text

    # a consequence after ", so" that closes on what is missing, in place of what happens
    for text in ("The batch used both slots, so every item left is one the queue does not include.",
                 "The cache expired, so nothing is reused.",
                 "The run stopped, so it cannot finish.",
                 "The cache expired, so it isn't reused."):
        assert vs.measure(text)["so_negations"] == [text], text
    for text in ("The batch used both slots, so any more items wait in the queue.",
                 "It ran, so it passed.",
                 "Nothing ran, and so on.",
                 "Lock the row so no other writer changes it.",
                 "The job ran, sometimes with no output.",
                 "The hall opened, so the piano plays.",
                 "It ran, so we shipped; nothing broke."):
        assert vs.measure(text)["so_negations"] == [], text

    # "hold" and "keeps" make a thing the actor; a person writes has or
    # includes, or names who does what
    for text in ("The table holds every total.",
                 "Each tool held one secret.",
                 "A folder holding the logs.",
                 "If a rule must hold in every chat, run a program.",
                 "A project keeps the key in a file.",
                 "The assistant kept the file in the folder."):
        assert vs.measure(text)["holds_and_keeps"] == [text], text
    for text in ("The table has every total.",
                 "The household pays.",
                 "A threshold applies.",
                 "The holder pays.",
                 "Keep each step short.",
                 "The goalkeeper waits."):
        assert vs.measure(text)["holds_and_keeps"] == [], text

    # a sentence that steps out of an example to say it is one
    for text in ("The service and its key are made up for this page.",
                 "This lesson uses a fictional shop.",
                 "The numbers are for illustration.",
                 "The key is made up."):
        assert vs.measure(text)["frame_breaks"] == [text], text
    for text in ("An example project reads its key from a file.",
                 "She made up her mind.",
                 "The team is made up of five people.",
                 "The page loads."):
        assert vs.measure(text)["frame_breaks"] == [], text

    # every comma before a coordinating conjunction or a trailing reason is
    # listed, because only a reader can tell whether a second subject follows
    for text in ("This column shows the number, or how many records it has.",
                 "It can only append, and never takes anything back.",
                 "The PR says changes requested, because that is the last review.",
                 "The build failed, since the lockfile changed.",
                 "Put two concerns in one pass, and you will leave one unchecked.",
                 "It is short, but it is wrong.",
                 "It ran, so it passed.",
                 "Nobody asked, yet it shipped.",
                 "It did not stop, nor did it warn."):
        assert vs.measure(text)["comma_candidates"] == [text], text
    for text in ("It can only append and never takes anything back.",
                 "Once the evidence is on the page, an unsupported claim has nowhere to sit.",
                 "A record, a document and a line item."):
        assert vs.measure(text)["comma_candidates"] == [], text
    # a bare conjunction that a pronoun or a determiner follows may open a
    # second clause, so the sentence is listed for the writer to mark
    for text in ("The job retries only when the queue is full and the worker reports a timeout.",
                 "It stopped but it left a note.",
                 "Run it again or this test fails.",
                 "It ran so we shipped.",
                 "It was late yet they waited."):
        assert vs.measure(text)["missing_comma_candidates"] == [text], text
    for text in ("It can only append and never takes anything back.",
                 "The job retries, and the worker reports a timeout.",
                 "Grand and others reported it.",
                 "Salt and theory both mattered."):
        assert vs.measure(text)["missing_comma_candidates"] == [], text

    # tropes: phrasings a reader spots as machine-written, each listed for a rewrite
    for text in ("Open the log yourself where a mistake would cost you.",
                 "Pick a task you would act on, where a wrong answer would cost you something.",
                 "Check the numbers when it matters.",
                 "Read the contract where it really counts."):
        assert vs.measure(text)["stakes_tails"] == [text], text
    for text in ("The plan costs ten dollars.",
                 "Check where the cost is.",
                 "If the order matters, sort it first.",
                 "If the counts differ, stop."):
        assert vs.measure(text)["stakes_tails"] == [], text

    for text in ("The answer reads as if someone checked it.",
                 "A longer explanation makes it read as more certain.",
                 "The report sounds like a lawyer wrote it.",
                 "The page feels as though nobody tested it.",
                 "The summary comes across as confident.",
                 "None of the tests tried $50, the one total where the change shows.",
                 "The fix shows when you reload.",
                 "The new heading reads well.",
                 "The report reads clearly enough to ship.",
                 "It reads well enough.",
                 "The report reads clearly enough for most readers.",
                 "It reads well enough that nobody asked.",
                 "It reads well enough now.",
                 "Does it read well enough?",
                 "It reads well enough for a first draft.",
                 "It reads well enough — ship it."):
        assert vs.measure(text)["personified_impressions"] == [text], text
    for text in ("The parser reads the file as text.",
                 "It reads every line.",
                 "Add a note like this one.",
                 "Check what the capture shows.",
                 "The log shows where the change landed.",
                 "The bug shows up when you reload.",
                 "## What the simulation shows\n\nIn round 1, the assistant said so.",
                 "The table shows when each job ran.",
                 "The log shows in detail what happened.",
                 "The script reads clearly marked fields.",
                 "The loop shows clearly enough detail to debug.",
                 "The parser reads fine enough of the file."):
        assert vs.measure(text)["personified_impressions"] == [], text

    for text in ("A list of sources helps less than it seems.",
                 "The fix is harder than it looks.",
                 "It takes longer than you might think.",
                 "The gap is smaller than it appears."):
        assert vs.measure(text)["hedged_comparisons"] == [text], text
    for text in ("It ran faster than it did yesterday.",
                 "The fix is harder than the first one."):
        assert vs.measure(text)["hedged_comparisons"] == [], text

    for text in ("Ask for the log line instead: the time and the message.",
                 "Instead, ask for the log."):
        assert vs.measure(text)["instead_pivots"] == [text], text
    for text in ("Run it instead.",
                 "Ask for the log line."):
        assert vs.measure(text)["instead_pivots"] == [], text

    stacked = ("Ask for the log beside each step, such as the time, the command, and its output, "
               "read the run one step at a time, down to each flag inside a command, and "
               "rerun the step yourself where a mistake would cost you.")
    assert vs.measure(stacked)["stacked_sentences"] == [stacked]
    for text in ("Ask for the log of each step, and doubt what passes for a log.",
                 "Bring a pen, a pad, a ruler, and a laptop.",
                 "word " * 35 + "end."):
        assert vs.measure(text)["stacked_sentences"] == [], text

    # a paragraph of short sentences in a row, or of sentences opening the same
    # way, reads as choppy; the paragraph is listed whole
    choppy = ("So ask for proof for each claim. Proof is something you can check yourself. "
              "It can be the words quoted from a page with its link. It can be a command "
              "the assistant ran with what it printed. To give you proof, the assistant has "
              "to do the checking.")
    assert vs.measure(choppy)["choppy_runs"] == [choppy]
    same_start = ("It can be the page that the search found on the first try today. "
                  "It can be the command that the assistant ran with what it printed.")
    assert vs.measure(same_start)["choppy_runs"] == [same_start]
    for text in ("So ask for proof for each claim: words quoted from a page with its link or a "
                 "command the assistant ran with what it printed. Proof is something you can "
                 "check yourself, and to give it to you the assistant has to do the checking first.",
                 "Short one. Short two.\n\nShort three. Then a much longer sentence that carries "
                 "the paragraph's point to its end.",
                 "- one item\n- two item\n- three item"):
        assert vs.measure(text)["choppy_runs"] == [], text

    # a connecting word may open one paragraph; the second paragraph it opens is listed
    formula = ("An assistant writes tests that pass.\n\nSo a passing test proves little.\n\n"
               "Then break the code on purpose.\n\nSo ask for the expected answers first.")
    assert vs.measure(formula)["repeated_openers"] == ["So ask for the expected answers first."]
    twins = "The test passes.\n\nThe code is wrong."
    assert vs.measure(twins)["repeated_openers"] == ["The code is wrong."]
    # markup around the first word does not hide it
    assert vs.measure("**So** one.\n\nA two.\n\nSo three.")["repeated_openers"] == ["So three."]
    # a heading starts a new section, even with no blank line under it
    assert vs.measure("## One\nSo one.\n\nSo two.")["repeated_openers"] == ["So two."]
    # bullets, a bare dash, and a word repeated two paragraphs later are not listed
    for text in ("The test passes.\n\nA change breaks it.\n\nThe code is wrong.",
                 "1. So one\n\n1. So two",
                 "## One\n\nSo one.\n\n## Two\n\nSo two.",
                 "## One\nSo one.\n\n## Two\nSo two.",
                 "—\n\n— a dash."):
        assert vs.measure(text)["repeated_openers"] == [], text

    m = vs.measure("Alpha — beta — gamma.")
    assert m["em_dashes"] == 2, m
    # an unknown band name must be a clear refusal, not a traceback
    fd, path = tempfile.mkstemp(suffix=".txt")
    with os.fdopen(fd, "w") as fh:
        fh.write("A sentence about nothing.")
    fd2, listed = tempfile.mkstemp(suffix=".txt")
    with os.fdopen(fd2, "w") as fh:
        fh.write("It shows the number, or how many records it has. It stopped but it left a note. "
                 "The cache expired, so nothing is reused. A row holds the total. "
                 "The key is made up for this page. "
                 "Check it where a mistake would cost you.")
    try:
        proc = subprocess.run([sys.executable, os.path.join(HERE, "voice_stats.py"), listed],
                              capture_output=True, text=True)
        assert "\ncomma candidates (2)" in proc.stdout, proc
        assert "  It shows the number, or how many records it has." in proc.stdout, proc
        assert "missing comma candidates (1)" in proc.stdout, proc
        assert "  It stopped but it left a note." in proc.stdout, proc
        listing = lambda header: proc.stdout.split(header)[1].split("\n\n")[0]
        assert "\n  The cache expired, so nothing is reused." in listing("so negations (1)"), proc
        assert "\n  A row holds the total." in listing("holds and keeps (1)"), proc
        assert "\n  The key is made up for this page." in listing("frame breaks (1)"), proc
        assert "\n  Check it where a mistake would cost you." in listing("stakes tails (1)"), proc
        for header in ("personified impressions (0)", "hedged comparisons (0)",
                       "instead pivots (0)", "stacked sentences (0)", "choppy runs (1)"):
            assert header in proc.stdout, header
        proc = subprocess.run([sys.executable, os.path.join(HERE, "voice_stats.py"),
                               path, "--band", "bogus=1:2"],
                              capture_output=True, text=True)
        assert proc.returncode != 0, proc
        assert "unknown band" in (proc.stdout + proc.stderr), proc
        assert "Traceback" not in (proc.stdout + proc.stderr), proc
        proc = subprocess.run([sys.executable, os.path.join(HERE, "voice_stats.py"),
                               path, "--band", "hedges=x:y"],
                              capture_output=True, text=True)
        assert "needs MIN:MAX" in (proc.stdout + proc.stderr), proc
        proc = subprocess.run([sys.executable, os.path.join(HERE, "voice_stats.py"),
                               path, "--json"],
                              capture_output=True, text=True)
        assert proc.returncode == 2, proc
        assert "unrecognized arguments: --json" in proc.stderr, proc
    finally:
        os.unlink(path)
        os.unlink(listed)

    print("test_voice_stats: all assertions passed")


if __name__ == "__main__":
    main()
