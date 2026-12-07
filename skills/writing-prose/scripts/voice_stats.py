#!/usr/bin/env python3
"""Measure the prose habits the operator's voice rules are stated in terms of.

Rates are per 100 sentences so a short deliverable and a long one compare.
Bands are seeded from a measured comparison against the operator's own writing;
override with --band name=min:max. Exits 1 when a band is missed.
"""
import argparse, json, re, statistics, sys

BANDS = {           # name: (min, max) rate per 100 sentences, None = unbounded
    "inversions": (None, 2.0),
    "hedges": (8.0, None),
    "long_sentences_pct": (20.0, None),
}
# Reported but NOT gated: the detector counts any mid-sentence capitalised token,
# so a deliverable's own step labels ("Probe", "Green", "Red") inflate it and it
# scores well on prose that names nothing concrete. Read the number, do not trust
# it as a gate until it distinguishes proper nouns from capitalised labels.
ADVISORY = ("not_uses", "named_specifics", "short_sentences_pct", "em_dashes")
HEDGES = (r"pretty much|a bit|I'm sure|hopefully|a little|roughly|about|mostly|"
          r"usually|often|tends to|and so on|so far|for now|in practice")
# Saying what a thing is NOT before saying what it is. Counting the bare word
# "not" instead lets the same habit through under a synonym ("rather than") and
# pushes a rewrite toward swapping words rather than restructuring the sentence.
INVERSIONS = (r",\s*not\b|\bis not\b[^.]{0,80}\.\s*It is\b|\brather than\b|"
              r"\binstead of\b|\bas opposed to\b|\bnot\b[^.]{0,40}\bbut\b")
# Ending a clause on what nobody did, where the sentence could name the actor
# that stayed silent: "and nothing reports it" for "the parser raises no error".
SILENT_TAIL = re.compile(r",\s*and\s+(?:nothing|nobody|no one)\b(?!\s+else)|"
                         r"\bwithout (?:a word|anyone|anybody|being told|a warning)\b|"
                         r"\bwith nothing said\b|"
                         r"\bnothing (?:reports|says|tells|warns|notices|flags)\b", re.I)
# A verb that closes a question without naming the act that closed it: "nobody
# has settled" for "nobody has checked". Verb forms only, so "resolver" and
# "settlement" stay out.
CLOSING_VERB = re.compile(r"\b(?:settl|resolv)(?:e|es|ed|ing)\b", re.I)
# A clause tacked on with ", and" that lands on an absence reads as a punchline
# and tells the reader to be alarmed before the body has shown anything.
PUNCHLINE = re.compile(r",\s*and\b[^.;:]{0,60}?\b(?:no|none|nothing|never|nobody|no one|not one)\b", re.I)
# The same zinger after ", so": the consequence names what is missing instead of
# what happens, as in "so the next run does not reuse it".
SO_NEGATION = re.compile(r",\s*so\b[^.;:]{0,80}?(?:\b(?:no|none|nothing|never|nobody|no one|not|cannot)\b|n't\b)", re.I)
# A comma before a coordinating conjunction or a trailing reason is right only
# when a second subject follows, or the main clause is negative, and only a
# reader can tell which.
COMMA_CANDIDATE = re.compile(r",\s+(?:for|and|nor|but|or|yet|so|because|since)\b", re.I)
# A bare conjunction that a pronoun or a determiner follows usually opens a
# second clause, which needs the comma. "For" is left out because it is nearly
# always a preposition, and "nor" because the verb comes before its subject.
MISSING_COMMA = re.compile(r"(?<!,)\s(?:and|but|or|so|yet)\s+(?:a|an|the|this|that|these|those|each|every|its|his|her|their|our|my|your|i|you|he|she|it|we|they)\b", re.I)
HOLD_KEEP = re.compile(r"\b(?:hold|holds|holding|held|keeps|kept)\b", re.I)
FRAME_BREAK = re.compile(r"\bthis\s+(?:page|lesson)\b|\bmade\s+up\b(?!\s+of\b|\s+\w+\s+mind)|\bfictional\b|"
                         r"\bfor\s+illustration\b", re.I)
# Tropes: phrasings a reader spots as machine-written. A stakes tail waves at
# unnamed consequences in place of naming the case.
STAKES_TAIL = re.compile(r"\b(?:where|when|whenever|if)\b[^.;:]{0,40}?\b(?:(?:would|could|will|might)\s+cost|"
                         r"costs?\s+(?:you|us|them)|(?:it|that|this)\s+(?:really\s+)?(?:counts|matters))\b", re.I)
# A text that "reads as if", "reads well", or "makes it look" something, or a
# change that "shows" with no object, in place of saying who sees or believes what.
PERSONIFIED = re.compile(r"\b(?:reads?|looks?|sounds?|feels?|seems?)\s+(?:as\s+(?:if|though)|like)\b|"
                         r"\breads?\s+as\s+(?:more|less)\b|\bcomes?\s+across\s+as\b|"
                         r"\b(?:where|when|whenever|until|once)\s+(?:\S+\s+){1,4}?shows?(?=\s*[.,;:)]|\s*$)|"
                         r"\bshows?(?=[ \t]+(?:when|whenever|once|after)[ \t]+(?:you|we|they|I|someone|people)\b)|"
                         r"\b(?:reads?|shows?)\s+(?:well|badly|clearly|cleanly|clean|better|worse|naturally|"
                         r"fine|smoothly|awkwardly|plainly)(?=\s*[.,;:)!]|\s+enough\b(?!\s+(?!(?:to|for|that|now)\b)\w)|\s*$)|"
                         r"\bmakes?\s+(?:it|them|this|that)\s+(?:read|look|sound|feel|seem)\b", re.I)
# "Helps less than it seems": a comparison against an impression nobody stated.
HEDGED_COMPARISON = re.compile(r"\bthan\s+(?:it|they|this|that|you|one)\s+(?:might\s+|would\s+|may\s+)?"
                               r"(?:seems?|looks?|sounds?|appears?|think|expect|imagine)\b", re.I)
# A pivot that sets up a reveal: "Ask for X instead: ..." or "Instead, ...".
INSTEAD_PIVOT = re.compile(r"\binstead\s*:|^Instead,", re.I)
# A sentence that strings several instructions or clauses into one breath.
STACKED_WORDS, STACKED_COMMAS = 30, 3
# The opposite fault: a paragraph cut into short sentences that make one point,
# or sentences that open the same way, where a conjunction or ";" would join them.
CHOPPY_WORDS, CHOPPY_RUN = 13, 3


def choppy(paragraph):
    sents = sentences(paragraph)
    run = 0
    for i, s in enumerate(sents):
        run = run + 1 if len(s.split()) < CHOPPY_WORDS else 0
        if run >= CHOPPY_RUN:
            return True
        if i and s.lower().split()[:2] == sents[i - 1].lower().split()[:2]:
            return True
    return False


# A connecting word that opens one paragraph after another becomes a formula.
CONNECTORS = {"so", "then", "but", "and", "also", "yet", "still", "now", "next",
              "however", "instead", "again", "therefore", "thus", "finally"}


HEADING = re.compile(r"#{1,6}\s")


def repeated_openers(text):
    listed, previous, used = [], None, set()
    for p in (p.strip() for p in re.split(r"\n\s*\n", text)):
        if not p or BULLET.search("\n" + p):
            continue
        if HEADING.match(p):
            previous, used = None, set()
            p = p.partition("\n")[2].strip()
            if not p:
                continue
        word = re.sub(r"^\W+|\W+$", "", p.split()[0]).lower()
        if word and (word == previous or word in used):
            listed.append(p)
        previous = word
        if word in CONNECTORS:
            used.add(word)
    return listed


MAXIM = re.compile(r"^(?:A|An|The|One)\s+\S+(?:\s+\S+){0,8}\s+is\s+(?:\S+\s*){1,6}\.$")
BULLET = re.compile(r"\n[ \t]*(?:[*•-]|\d+[.)])[ \t]+")


def sentences(text):
    head, *items = BULLET.split("\n" + text)
    pieces = [head] + [p for item in items for p in re.split(r"\n\s*\n", item, maxsplit=1)]
    return [s.strip() for piece in pieces
            for s in re.split(r"(?<=[.?!])\s+", piece) if s.strip()]


def load(path, is_json):
    if not is_json:
        return open(path, encoding="utf-8").read()
    data = json.load(open(path, encoding="utf-8"))
    parts = []
    for unit in data["units"]:
        parts.append(unit.get("headline", ""))
        parts += [p["text"] for p in unit.get("prose", [])]
    return re.sub(r"\s+", " ", " ".join(parts))


def measure(text):
    sents = sentences(text)
    n = len(sents) or 1
    words = [len(s.split()) for s in sents]
    rate = lambda count: round(100.0 * count / n, 1)
    named = [t for s in sents for t in s.split()[1:]
             if re.match(r"^[A-Z][a-z]{2,}", t) or re.search(r"[a-z][._-][a-z]", t)]
    return {
        "sentences": len(sents),
        "median_words": statistics.median(words) if words else 0,
        "inversions": rate(len(re.findall(INVERSIONS, text, re.I))),
        "not_uses": rate(len(re.findall(r"\bnot\b", text, re.I))),
        "hedges": rate(len(re.findall(HEDGES, text, re.I))),
        "named_specifics": rate(len(named)),
        "long_sentences_pct": round(100.0 * sum(1 for w in words if w >= 20) / n, 1),
        "short_sentences_pct": round(100.0 * sum(1 for w in words if w <= 5) / n, 1),
        "em_dashes": len(re.findall("—", text)),
        "maxim_candidates": [s for s in sents if MAXIM.match(s)],
        "silent_tails": [s for s in sents if SILENT_TAIL.search(s)],
        "comma_candidates": [s for s in sents if COMMA_CANDIDATE.search(s)],
        "missing_comma_candidates": [s for s in sents if MISSING_COMMA.search(s)],
        "closing_verbs": [s for s in sents if CLOSING_VERB.search(s)],
        "punchlines": [s for s in sents if PUNCHLINE.search(s)],
        "so_negations": [s for s in sents if SO_NEGATION.search(s)],
        "holds_and_keeps": [s for s in sents if HOLD_KEEP.search(s)],
        "frame_breaks": [s for s in sents if FRAME_BREAK.search(s)],
        "stakes_tails": [s for s in sents if STAKES_TAIL.search(s)],
        "personified_impressions": [s for s in sents if PERSONIFIED.search(s)],
        "hedged_comparisons": [s for s in sents if HEDGED_COMPARISON.search(s)],
        "instead_pivots": [s for s in sents if INSTEAD_PIVOT.search(s)],
        "stacked_sentences": [s for s in sents if len(s.split()) >= STACKED_WORDS
                              and s.count(",") >= STACKED_COMMAS],
        "choppy_runs": [p.strip() for p in re.split(r"\n\s*\n", text)
                        if not BULLET.search("\n" + p) and choppy(p)],
        "repeated_openers": repeated_openers(text),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path")
    ap.add_argument("--json", action="store_true", help="path is the outline extractor's JSON output")
    ap.add_argument("--band", action="append", default=[], metavar="NAME=MIN:MAX")
    args = ap.parse_args()
    bands = dict(BANDS)
    for spec in args.band:
        name, _, pair = spec.partition("=")
        if name not in BANDS:
            raise SystemExit("unknown band %r; known: %s"
                             % (name, ", ".join(sorted(BANDS))))
        low, _, high = pair.partition(":")
        try:
            bands[name] = (float(low) if low else None, float(high) if high else None)
        except ValueError:
            raise SystemExit("band %s needs MIN:MAX numbers, got %r" % (name, pair))

    m = measure(load(args.path, args.json))
    print("%d sentences, median %g words" % (m["sentences"], m["median_words"]))
    print("%-22s %8s  %s" % ("measure", "rate", "band"))
    failed = []
    for name, (low, high) in bands.items():
        value = m[name]
        ok = (low is None or value >= low) and (high is None or value <= high)
        window = "%s to %s" % (low if low is not None else "-", high if high is not None else "-")
        print("%-22s %8.1f  %-12s %s" % (name, value, window, "" if ok else "MISSED"))
        if not ok:
            failed.append(name)
    print("\nreported, not gated:")
    for name in ADVISORY:
        print("%-22s %8.1f" % (name, m[name]))
    print("\nmaxim candidates (%d) -- mark each keep or cut, none may pass unmarked:"
          % len(m["maxim_candidates"]))
    for s in m["maxim_candidates"]:
        print("  " + s)
    print("\nsilent tails (%d) -- name the actor that stayed silent, or mark keep:"
          % len(m["silent_tails"]))
    for s in m["silent_tails"]:
        print("  " + s)
    print("\nclosing verbs (%d) -- name the act that would close it (checked,"
          " confirmed, tested, decided), or mark keep:" % len(m["closing_verbs"]))
    for s in m["closing_verbs"]:
        print("  " + s)
    print("\npunchlines (%d) -- in a title, headline, or opening sentence, cut;"
          " elsewhere mark keep or cut:" % len(m["punchlines"]))
    for s in m["punchlines"]:
        print("  " + s)
    print("\nso negations (%d) -- rewrite the consequence after \"so\" as what"
          " happens:" % len(m["so_negations"]))
    for s in m["so_negations"]:
        print("  " + s)
    tropes = (("holds and keeps", "holds_and_keeps",
               "make a person the subject, or write has or includes"),
              ("frame breaks", "frame_breaks",
               "say it is an example in a noun, such as \"an example project\", or cut the sentence"),
              ("stakes tails", "stakes_tails", "name the case, or cut the clause"),
              ("personified impressions", "personified_impressions", "say who believes what"),
              ("hedged comparisons", "hedged_comparisons", "say what it does and what it misses"),
              ("instead pivots", "instead_pivots", "state the thing directly"),
              ("stacked sentences", "stacked_sentences",
               "split into one instruction or one fact per sentence"),
              ("choppy runs", "choppy_runs",
               "recast sentences that make one point as one sentence"),
              ("repeated openers", "repeated_openers",
               "open the paragraph with its topic sentence, or with a different word"))
    for header, key, fix in tropes:
        print("\n%s (%d) -- trope, rewrite every one: %s:" % (header, len(m[key]), fix))
        for s in m[key]:
            print("  " + s)
    print("\ncomma candidates (%d) -- mark each keep or cut with the CLAUDE.md"
          " comma rule that allows it:" % len(m["comma_candidates"]))
    for s in m["comma_candidates"]:
        print("  " + s)
    print("\nmissing comma candidates (%d) -- mark each add or leave: a second"
          " subject after the conjunction needs the comma:" % len(m["missing_comma_candidates"]))
    for s in m["missing_comma_candidates"]:
        print("  " + s)
    if failed:
        print("\n%d band(s) missed: %s" % (len(failed), ", ".join(failed)))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
