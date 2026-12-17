#!/usr/bin/env python3
"""List the sentences that may break one Communication Style rule.

usage: rule_check.py RULE FILE...    rule_check.py --list
Prints FILE:LINE: sentence for each candidate, then a count. Reads plain text.
"""
import re, sys

SUBORDINATOR = (r"(?:if|when|whenever|although|though|because|since|after|before|once|while|unless|until|"
                r"where|as soon as)")
# An opener that makes the first comma end a leading phrase, not a clause.
OPENER = re.compile(r"^(?:" + SUBORDINATOR + r"|in|on|at|by|for|with|without|from|after|during|"
                    r"\w+ing|\w+ed|then|now|here|there|last|first|next|later|today|yes|no)\b", re.I)
VERBS = ("add|answer|approve|ask|build|change|check|choose|click|close|compare|copy|count|cross|cut|decide|"
         "delete|drop|edit|enter|explain|fill|find|fix|follow|give|go|keep|leave|let|list|load|look|make|mark|"
         "move|name|note|open|paste|pick|place|play|predict|press|put|rate|read|record|reload|remove|repeat|"
         "reset|return|run|save|search|see|select|send|set|share|show|skip|sort|start|stop|submit|swap|"
         "switch|take|tap|tell|test|trust|try|turn|type|undo|use|wait|watch|write")
NEGATIVE = re.compile(r"\b(?:no|not|never|none|nothing|nobody|neither|nor|without|cannot)\b|n't\b", re.I)
SUBJECT = r"(?:it|they|you|we|he|she|i|there|this|these|those)"
FINITE = r"(?:is|are|was|were|has|have|had|does|do|did|can|could|will|would|should|must|may|might|\w+s|\w+ed)"
THAT_VERB = (r"(?:says?|said|shows?|showed|means?|meant|knows?|knew|thinks?|thought|believes?|believed|finds?|"
             r"found|notices?|noticed|ensures?|ensured|checks?|checked|assumes?|assumed|claims?|claimed|"
             r"suggests?|suggested|proves?|proved|learns?|learned|realizes?|realized|sees?|saw|hopes?|expects?|"
             r"feels?|guess(?:es)?|predicts?|decides?|decided)")
DETERMINER = r"(?:the|a|an|it|this|they|you|we|he|she|its|their|each|every|your|our|nothing|no)"
# "-ise" words that American English spells the same way.
ISE_WORDS = {"advise", "arise", "bruise", "chastise", "circumcise", "clockwise", "comprise", "compromise",
             "concise", "cruise", "demise", "despise", "devise", "disguise", "enterprise", "excise",
             "exercise", "expertise", "franchise", "improvise", "incise", "likewise", "merchandise", "noise",
             "otherwise", "paradise", "poise", "praise", "precise", "premise", "promise", "raise", "revise",
             "rise", "supervise", "surmise", "surprise", "televise", "treatise", "wise", "vise"}

RULES = {
    "possessive": ("the possessive rule: a singular noun takes 's",
                   re.compile(r"(?<!['‘\w])\w+s['’](?=\s+\w)")),
    "series-comma": ("the series comma: a comma after every term but the last",
                     re.compile(r"\b\w+, (?!(?:" + SUBJECT + r"|" + SUBORDINATOR + r"|which|who|such|so|and|or)\b)"
                                r"\w+(?: \w+){0,2} (?:and|or) \w+", re.I)),
    "leading-clause": ("the parenthetic comma: a comma after a leading subordinate clause",
                       re.compile(r"^" + SUBORDINATOR + r"\b[^,;:]{25,}[.;:!?]?$", re.I)),
    "trailing-comma": ("the parenthetic comma: a comma before a trailing phrase only when the sentence means "
                       "the same without it",
                       re.compile(r",\s+(?:with|without|using|by|through|including|making|leaving|giving|because)\b")),
    "conjunction-comma": ("the conjunction comma: a comma before a conjunction only when a clause with its own "
                          "subject follows, or a negative main clause needs it before because",
                          re.compile(r",\s+(?:for|and|nor|but|or|yet|so|because|since)\b", re.I)),
    "clause-comma": ("the conjunction comma: a missing comma before a clause with its own subject",
                     re.compile(r"(?<!,)\s(?:and|but|or|so|yet)\s+(?:(?:i|you|he|she|it|we|they)\s+\w+|"
                                r"(?:the|a|an|this|that|these|those|each|every|its|his|her|their|our|my|your)\s+"
                                r"\w+\s+" + FINITE + r")\b", re.I)),
    "instruction-pair": ("the conjunction comma: two verbs that each give an instruction take a comma",
                         re.compile(r"(?:^|[.:;!?]\s+|,\s+)(?:then\s+)?(?:" + VERBS + r")\b[^.,;:!?]{0,80}?(?<!,)"
                                    r"\s(?:and|or)\s+(?:then\s+)?(?:" + VERBS + r")\b", re.I)),
    "comma-splice": ("independent clauses joined by a comma", None),
    "dangling": ("the opening participle: it must refer to the subject",
                 re.compile(r"^\w+(?:ing|ed)\b[^,.;:]{0,60},")),
    "passive": ("the active voice",
                re.compile(r"\b(?:is|are|was|were|be|been|being|gets|got)\s+(?:\w+ly\s+)?(?:\w+ed|built|done|"
                           r"given|known|made|seen|shown|taken|told|written|found|kept|left|run|sent|caught|"
                           r"bought|brought|held)\b", re.I)),
    "negatives": ("the positive form: at most one negative word in a sentence", None),
    "needless": ("needless words: an announcement or a filler word",
                 re.compile(r"\b(?:here is|here are|here's|the following|note that|it is worth|it's worth|let's|"
                            r"let us|in order to|the fact that|it should be noted|keep in mind|as mentioned|"
                            r"as noted|basically|actually|simply)\b", re.I)),
    "dropped-that": ("related words together: restore a dropped that",
                     re.compile(r"\b" + THAT_VERB + r"\s+" + SUBJECT + r"\s+" + FINITE + r"\b|"
                                r"(?<![,;:])\sso\s+" + DETERMINER + r"\s+\w+", re.I)),
    "abbreviation": ("translate every label and abbreviation the first time", None),
    "symbols": ("plain sentences: no rationale:, plus, or symbols in prose",
                re.compile(r"\b(?:rationale|tl;dr|tldr)\s*:|\s[+→=]\s|(?<![\w./])[a-z]+/[a-z]+(?![\w./])|\bplus\b|->|=>", re.I)),
    "dates": ("dates as 2026-09-22",
              re.compile(r"\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2}\b(?!:)|"
                         r"\b\d{1,2}\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\b|"
                         r"\b\d{1,2}/\d{1,2}/\d{2,4}\b|\b\d{4}/\d{1,2}/\d{1,2}\b", re.I)),
    "courtroom": ("courtroom words",
                  re.compile(r"\b(?:verdict|ruling|rests? on|the case (?:for|against)|settle[sd]?|settling|"
                             r"resolve[sd]?|resolving|acquit\w*|exonerat\w*)\b", re.I)),
    "condition-first": ("the condition before the consequence", re.compile(r"(?<!^)\b(?:if|unless)\b", re.I)),
    "negated-subject": ("a negated noun as the subject",
                        re.compile(r"(?:^|[:;]\s+|,\s+(?:and|but|so)\s+)(?:nothing|nobody|no one|none|no \w+)\s+\w+",
                                   re.I)),
    "vague-authority": ("ask directly, without vague authorities",
                        re.compile(r"\b(?:convention(?:al(?:ly)?)?|best practices?|it is recommended|"
                                   r"it's recommended|one should|experts? (?:say|agree)|generally accepted|"
                                   r"industry standard)\b", re.I)),
    "urgency-labels": ("say what makes it urgent",
                       re.compile(r"\b(?:critical(?:ly)?|strategic(?:ally)?|crucial(?:ly)?|vital|essential)\b", re.I)),
    "shorthand": ("a behavior in plain words",
                  re.compile(r"\b(?:gracefully|seamlessly|robustly|out of the box|under the hood|just works|"
                             r"automagically|elegantly)\b", re.I)),
    "british": ("American English", None),
}

BRITISH = re.compile(r"\b(?:behavio|colo|favo|hono|labo|neighbo|flavo|humo|rumo|harbo|vapo|armo|endeavo|savo|"
                     r"parlo|odo|rigo|vigo)ur\w*|\b(?:centre|metre|theatre|grey|learnt|spelt|whilst|amongst|"
                     r"catalogue|programme|travelled|travelling|modelled|labelled|cancelled|judgement|"
                     r"\w+ysed?|\w+ysing)\b", re.I)
ISE = re.compile(r"\b(\w+is)(?:e|ed|es|ing|ation|ations)\b", re.I)
SPLICE = re.compile(r",\s+(?:(?:it|this|they|we|you|i|he|she|there)\s+" + FINITE + r"|then\s+\w+)\b", re.I)


def sentences(text):
    """Yield (line, sentence) for each sentence; a bullet or a paragraph ends one."""
    item = re.compile(r"[^\n]+(?:\n(?![ \t]*(?:[*•-]|\d+[.)])[ \t]+)[^\n]+)*")
    marker = re.compile(r"^[ \t]*(?:[*•-]|\d+[.)])[ \t]+")
    boundary = re.compile(r"(?<=[.?!])\s+(?=[A-Z\"“‘'(])")
    for piece in item.finditer(text):
        bullet = marker.match(piece.group())
        start = piece.start() + (bullet.end() if bullet else 0)
        body = text[start:piece.end()]
        cuts = [0] + [m.end() for m in boundary.finditer(body)] + [len(body)]
        for a, b in zip(cuts, cuts[1:]):
            s = body[a:b].strip()
            if s:
                yield text.count("\n", 0, start + a) + 1, re.sub(r"\s+", " ", s)


def british(s):
    return BRITISH.search(s) or any((m.group(1) + "e").lower() not in ISE_WORDS for m in ISE.finditer(s))


def is_candidate(rule, s):
    if rule == "negatives":
        return len(NEGATIVE.findall(s)) >= 2
    if rule == "comma-splice":
        return bool(SPLICE.search(s)) and not OPENER.match(s)
    if rule == "british":
        return british(s)
    if rule == "symbols":
        s = re.sub(r"\$\{[^}]*\}", "", s)
    return bool(RULES[rule][1].search(s))


def candidates(rule, text):
    if rule == "abbreviation":
        seen, out = set(), []
        for n, s in sentences(text):
            new = {t.rstrip("s") for t in re.findall(r"\b[A-Z][A-Z0-9]+s?\b", s)} - seen
            if new:
                seen |= new
                out.append((n, s))
        return out
    return [(n, s) for n, s in sentences(text) if is_candidate(rule, s)]


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__.strip())
        return 2
    if argv[0] == "--list":
        for name, (label, _) in RULES.items():
            print("%-17s %s" % (name, label))
        return 0
    rule, paths = argv[0], argv[1:]
    if rule not in RULES:
        print("unknown rule %r; run rule_check.py --list" % rule, file=sys.stderr)
        return 2
    if not paths:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    texts = []
    for path in paths:
        try:
            with open(path, encoding="utf-8") as f:
                texts.append((path, f.read()))
        except (OSError, UnicodeDecodeError) as e:
            print("cannot read %s: %s" % (path, e), file=sys.stderr)
            return 2
    total = 0
    for path, text in texts:
        for n, s in candidates(rule, text):
            print("%s:%d: %s" % (path, n, s))
            total += 1
    print("%d candidate(s) for %s -- %s; mark each fix or keep" % (total, rule, RULES[rule][0]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
