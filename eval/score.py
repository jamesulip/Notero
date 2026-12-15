"""Score transcripts against references, split by language mix.

Phase 2's exit criterion is "live WER within ~5 points of your offline number",
which only means something if both numbers come out of the same scorer. This is
that scorer -- run it on the offline output to establish the baseline, then on
the live pipeline's output to measure what the streaming layer cost you.

Layout:

    eval/manifest.json   [{"id", "audio", "ref", "category"}, ...]
    eval/refs/<id>.txt   reference transcript
    <hyp-dir>/<id>.txt   system output to score

    ./.venv/bin/python eval/score.py <hyp-dir> [--label offline]

`category` is one of tagalog / english / mixed. The split matters: section 3
predicts Taglish degrades worst under streaming, so a single pooled WER would
hide exactly the failure this project is most exposed to.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
import unicodedata
from collections import Counter, defaultdict
from collections.abc import Sequence
from functools import lru_cache
from pathlib import Path

EVAL_DIR = Path(__file__).resolve().parent
CATEGORIES = ("tagalog", "english", "mixed")


def normalize(text: str) -> list[str]:
    """Casing and punctuation are the cleanup pass's job, not the ASR's."""
    text = unicodedata.normalize("NFKC", text).lower()
    text = text.replace("’", "'").replace("‘", "'")
    # Keep intra-word apostrophes (Tagalog "ng'", English "don't"), drop the rest.
    text = re.sub(r"[^\w\s']", " ", text)
    text = re.sub(r"(?<!\w)'|'(?!\w)", " ", text)
    return text.split()


def _masks(tokens):
    """One bit per position, built lazily to bound space for large vocabularies."""
    positions = defaultdict(list)
    for i, token in enumerate(tokens):
        positions[token].append(i)

    @lru_cache(maxsize=1024)
    def mask(token):
        bits = 0
        for j in positions.get(token, ()):
            bits |= 1 << j
        return bits

    return mask


def _advance(positive, negative, matches):
    """Myers' bit-vector recurrence, with bit j representing column j+1.

    Horizontal differences between neighbouring edit costs are -1, 0 or +1.
    The two masks record +1 and -1. Addition carries through runs of +1,
    propagating the effect of a match without visiting individual cells.
    """
    same = (((matches & positive) + positive) ^ positive) | matches
    down = negative | ~(same | positive)
    up = positive & same
    # Column zero increases by one for each reference token.
    shifted = (down << 1) | 1
    different = matches | negative
    positive = (up << 1) | ~(different | shifted)
    negative = shifted & different
    # A move is optimal exactly when its predecessor costs one less.
    return positive, negative, (~(same | different), down, positive)  # sub, del, ins


def edit_distance(a: Sequence, b: Sequence) -> int:
    """Exact distance with no trace storage, for character scoring."""
    if len(a) < len(b):
        a, b = b, a
    mask = _masks(b)
    pos, neg = -1, 0
    for token in a:
        pos, neg, _ = _advance(pos, neg, mask(token))
    columns = (1 << len(b)) - 1
    return len(a) + (pos & columns).bit_count() - (neg & columns).bit_count()


def align(ref: Sequence[str], hyp: Sequence[str], *, match="eq",
          order=("sub", "del", "ins")) -> list[tuple[str, int | None, int | None]]:
    """Return an exact minimum-edit path, preserving the caller's tie order."""
    i, j = len(ref), len(hyp)
    mask = _masks(hyp)
    # Checkpoint long transcripts. Recompute one block at a time on the
    # return journey instead of retaining the entire edit grid.
    block = max(256, math.isqrt(i))
    pos, neg = -1, 0
    checkpoints = [(pos, neg)]
    for end in range(block, i, block):
        for k in range(end - block, end):
            pos, neg, _ = _advance(pos, neg, mask(ref[k]))
        checkpoints.append((pos, neg))

    priority = [(op, ("sub", "del", "ins").index(op)) for op in order]
    ops = []
    while i and j:
        pos, neg = checkpoints.pop()
        start = len(checkpoints) * block
        rows = []
        for k in range(start, i):
            pos, neg, moves = _advance(pos, neg, mask(ref[k]))
            rows.append(moves)
        while i > start and j:
            op = match
            if ref[i - 1] != hyp[j - 1]:
                moves = rows[i - start - 1]
                bit = 1 << (j - 1)
                op = next(name for name, index in priority if moves[index] & bit)
            i -= op != "ins"
            j -= op != "del"
            ops.append((op, None if op == "ins" else i, None if op == "del" else j))
    ops.extend(("del", k, None) for k in reversed(range(i)))
    ops.extend(("ins", None, k) for k in reversed(range(j)))
    ops.reverse()
    return ops


def levenshtein(ref: list[str], hyp: list[str]) -> tuple[int, int, int]:
    """Return substitutions, deletions and insertions, in that order."""
    counts = Counter(op for op, _, _ in align(ref, hyp))
    return counts["sub"], counts["del"], counts["ins"]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("hyp_dir", type=Path, help="directory of <id>.txt outputs")
    parser.add_argument("--label", default="system", help="name for this run")
    parser.add_argument("--manifest", type=Path, default=EVAL_DIR / "manifest.json")
    parser.add_argument("--taxonomy-out", type=Path, default=None, metavar="DIR",
                        help="also write the optional error-taxonomy report (eval/taxonomy.py) to DIR; "
                             "the table above is unchanged")
    args = parser.parse_args()

    if not args.manifest.exists():
        print(
            f"no manifest at {args.manifest}\n\n"
            "Create one alongside your eval audio:\n"
            '  [{"id": "clip01", "audio": "audio/clip01.wav",\n'
            '    "ref": "refs/clip01.txt", "category": "mixed"}]\n',
            file=sys.stderr,
        )
        return 1

    entries = json.loads(args.manifest.read_text())
    guarded = entries["items"] if isinstance(entries, dict) and "items" in entries else entries
    if args.taxonomy_out is not None and any(
            isinstance(e, dict) and str(e.get("ref", "")).endswith((".tagged.txt", ".json")) for e in guarded):
        print("stop: this manifest has tagged-text or JSON references. This scorer reads a reference as plain "
              "text and would count the tags and the JSON syntax as words. Use eval/taxonomy.py report with a "
              "manifest of its own for those.", file=sys.stderr)
        return 2
    # Reference paths are relative to the manifest, not to eval/, so an
    # alternate manifest elsewhere resolves its own refs.
    base = args.manifest.parent
    totals: dict[str, list[int]] = defaultdict(lambda: [0, 0, 0, 0])  # S, D, I, N
    missing = []

    for entry in guarded:
        hyp_path = args.hyp_dir / f"{entry['id']}.txt"
        if not hyp_path.exists():
            missing.append(entry["id"])
            continue
        ref = normalize((base / entry["ref"]).read_text())
        hyp = normalize(hyp_path.read_text())
        subs, dels, ins = levenshtein(ref, hyp)
        for bucket in (entry.get("category", "mixed"), "ALL"):
            acc = totals[bucket]
            acc[0] += subs
            acc[1] += dels
            acc[2] += ins
            acc[3] += len(ref)

    if missing:
        print(f"warning: {len(missing)} clips missing from {args.hyp_dir}: "
              f"{', '.join(missing[:5])}{'...' if len(missing) > 5 else ''}\n",
              file=sys.stderr)

    print(f"{args.label}\n")
    header = f"{'split':>9} {'WER':>7} {'sub':>6} {'del':>6} {'ins':>6} {'words':>7}"
    print(header)
    print("-" * len(header))
    for bucket in (*CATEGORIES, "ALL"):
        if bucket not in totals:
            continue
        subs, dels, ins, words = totals[bucket]
        wer = (subs + dels + ins) / words * 100 if words else 0.0
        print(f"{bucket:>9} {wer:>6.2f}% {subs:>6} {dels:>6} {ins:>6} {words:>7}")
    if args.taxonomy_out is not None:
        sys.path.insert(0, str(EVAL_DIR))
        import taxonomy

        report = taxonomy.report_from_manifest(args.manifest, args.hyp_dir, label=args.label,
                                               out_dir=args.taxonomy_out)
        print(f"\ntaxonomy: {report['corpus'].get('errors', 0)} errors -> {args.taxonomy_out}/taxonomy.json, taxonomy.md")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
