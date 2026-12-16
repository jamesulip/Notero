"""Frame-level diarization error rate, standard library only.

Scores a hypothesis (who spoke when) against a reference with the usual three
error classes, after the best one-to-one speaker mapping:

    missed     reference speech the hypothesis left without a speaker
    false      hypothesis speech where the reference has no speech
    confusion  speech given to a speaker that does not map to the true one

    DER = (missed + false + confusion) / total reference speech

Speech is counted per speaker per frame, so two people talking at once count
twice and a hypothesis that names only one of them is charged for the other as
"missed". A collar (default 0.25 s, the NIST convention) removes a band around
every reference turn boundary from the score, because nobody can mark a
boundary more precisely than that.

Inputs are RTTM or the JSON written by `diarbench`. Labels never have to match:
the mapping is chosen to maximise agreement, which is also what makes the
number honest about a diarizer that splits one person in two (the second half
is confusion) or fuses two people into one (one of them is confusion).

    python3 eval/der.py --ref fixtures/two-distinct.rttm --hyp run1.json
    python3 eval/der.py --ref REF.rttm --hyp HYP.rttm --collar 0 --json

Every number this produces on `make_multispeaker.py` fixtures is SYNTHETIC:
concatenated text-to-speech voices with exact boundaries. It supports A/B
comparison between two implementations on the same file. It says nothing
about real meetings, which have overlap, crosstalk, room acoustics and
voices that are not machine-generated.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path


@dataclass(frozen=True)
class Segment:
    start: float
    end: float
    speaker: str


@dataclass
class Score:
    total: float          # reference speech scored, in speaker-seconds
    missed: float
    false_alarm: float
    confusion: float
    ref_speakers: int
    hyp_speakers: int
    mapping: dict[str, str | None] = field(default_factory=dict)  # ref -> hyp

    @property
    def der(self) -> float:
        return (self.missed + self.false_alarm + self.confusion) / self.total if self.total else 0.0

    def as_dict(self) -> dict:
        t = self.total or 1.0
        return {
            "der": round(self.der, 6),
            "missed": round(self.missed / t, 6),
            "false_alarm": round(self.false_alarm / t, 6),
            "confusion": round(self.confusion / t, 6),
            "scored_speech_s": round(self.total, 3),
            "ref_speakers": self.ref_speakers,
            "hyp_speakers": self.hyp_speakers,
            "mapping": self.mapping,
        }


# --- reading -----------------------------------------------------------------

def read_rttm(path: Path) -> list[Segment]:
    out: list[Segment] = []
    for line in path.read_text().splitlines():
        parts = line.split()
        if len(parts) < 8 or parts[0] != "SPEAKER":
            continue
        start, duration = float(parts[3]), float(parts[4])
        out.append(Segment(start, start + duration, parts[7]))
    return out


def read_spans_json(path: Path) -> list[Segment]:
    """`diarbench` output: {"spans": [{"start": s, "end": s, "speaker": id}]}."""
    data = json.loads(path.read_text())
    spans = data["spans"] if isinstance(data, dict) else data
    return [Segment(float(s["start"]), float(s["end"]), str(s["speaker"])) for s in spans]


def read_segments(path: Path) -> list[Segment]:
    return read_spans_json(path) if path.suffix == ".json" else read_rttm(path)


def write_rttm(segments: list[Segment], path: Path, uri: str) -> None:
    lines = [
        f"SPEAKER {uri} 1 {s.start:.3f} {s.end - s.start:.3f} <NA> <NA> {s.speaker} <NA> <NA>"
        for s in sorted(segments, key=lambda s: (s.start, s.end))
    ]
    path.write_text("\n".join(lines) + "\n")


# --- scoring -----------------------------------------------------------------

def _speakers(segments: list[Segment]) -> list[str]:
    return sorted({s.speaker for s in segments})


def _frame_counts(ref, hyp, ref_ids, hyp_ids, frame, collar, skip_overlap):
    """Count identical speaker sets in runs between segment or collar edges."""
    if not math.isfinite(frame) or frame <= 0:
        raise ValueError("frame must be positive and finite")

    def boundary(t):
        # First frame whose centre >= t. Compare in seconds just as the
        # original frame loop did, even at floating-point half-frame ties.
        i = max(0, int(t / frame))
        return i + ((i + 0.5) * frame < t)

    events = []

    def interval(start, end, lane, speaker):
        lo, hi = boundary(start), boundary(end)
        if lo < hi:
            events.append((lo, lane, speaker, 1))
            events.append((hi, lane, speaker, -1))

    for lane, (segments, ids) in enumerate(((ref, ref_ids), (hyp, hyp_ids))):
        index = {s: i for i, s in enumerate(ids)}
        for s in segments:
            interval(s.start, s.end, lane, index[s.speaker])
            if lane == 0 and collar > 0:
                for edge in (s.start, s.end):
                    interval(edge - collar, edge + collar, 2, 0)

    # A speaker can have several overlapping turns. Count it once until
    # all its turns close. Collars are a third, exclusion-only lane.
    active = [Counter(), Counter(), Counter()]
    counts = Counter()
    last = 0
    for at, lane, speaker, delta in sorted(events):
        if at > last and not active[2] and not (skip_overlap and len(active[0]) > 1):
            counts[frozenset(active[0]), frozenset(active[1])] += at - last
        active[lane][speaker] += delta
        if not active[lane][speaker]:
            del active[lane][speaker]
        last = at
    return counts


def _assignment(cost):
    """Rectangular Hungarian algorithm. Each row needs a distinct column.

    Grow a path of zero reduced cost from each unmatched row to a free
    column. Potentials u, v make the minimum slack zero at each step.
    Column 0 is the root of the search, outside the input matrix.
    """
    n, m = len(cost), len(cost[0])
    u, v = [0] * (n + 1), [0] * (m + 1)
    owner, parent = [0] * (m + 1), [0] * (m + 1)
    for row in range(1, n + 1):
        owner[0] = row
        j = 0
        slack = [math.inf] * (m + 1)
        visited = set()
        while owner[j]:
            visited.add(j)
            i = owner[j]
            step = math.inf
            for k in range(1, m + 1):
                if k in visited:
                    continue
                reduced = cost[i - 1][k - 1] - u[i] - v[k]
                if reduced < slack[k]:
                    slack[k], parent[k] = reduced, j
                if slack[k] < step:
                    step, next_column = slack[k], k
            for k in range(m + 1):
                if k in visited:
                    u[owner[k]] += step
                    v[k] -= step
                else:
                    slack[k] -= step
            j = next_column
        while j:
            owner[j] = owner[parent[j]]
            j = parent[j]
    return {r - 1: j - 1 for j, r in enumerate(owner) if j and r}


def optimal_mapping(co: list[list[int]], *, legacy=False) -> dict[int, int | None]:
    """Maximise shared frames, retaining both scorers' historical tie rules."""
    if not co:
        return {}
    n, m = len(co), len(co[0])
    if not m:
        return dict.fromkeys(range(n))
    if legacy:
        # First permutation: smallest column per row, with None last.
        unit = (m + 1) ** n
        cost = [[-w * unit - (m - h) * (m + 1) ** (n - r - 1)
                 for h, w in enumerate(row)] for r, row in enumerate(co)]
    else:
        # The subset scorer preferred fewer pairs, then the smaller row
        # mask, then (from last column backwards) unused or the largest row.
        # Each field is strictly smaller than one unit of the preceding one.
        columns = [(n + 1) ** h for h in range(m)]
        masks = (n + 1) ** m
        pair = (1 << n) * masks
        unit = (n + 1) * pair
        cost = [[-w * unit + pair + (1 << r) * masks + (n - r) * columns[h]
                 for h, w in enumerate(row)] for r, row in enumerate(co)]
    # Dummy columns allow any number of speakers to go unmatched.
    for row in cost:
        row.extend([0] * n)
    chosen = _assignment(cost)
    return {r: chosen[r] if chosen[r] < m else None for r in range(n)}


def _statistics(ref, hyp, frame, collar, skip_overlap=False, *, legacy=False):
    ref_ids, hyp_ids = _speakers(ref), _speakers(hyp)
    counts = _frame_counts(ref, hyp, ref_ids, hyp_ids, frame, collar, skip_overlap)
    co = [[0] * len(hyp_ids) for _ in ref_ids]
    ref_time = [0] * len(ref_ids)
    for (rs, hs), count in counts.items():
        for r in rs:
            ref_time[r] += count
            for h in hs:
                co[r][h] += count

    mapping = optimal_mapping(co, legacy=legacy)
    parts = {"single": [0] * 4, "overlap": [0] * 4}
    ov_ref = ov_hit = hyp_ov = 0
    for (rs, hs), count in counts.items():
        nr, nh = len(rs), len(hs)
        correct = sum(mapping[r] in hs for r in rs)
        region = parts["overlap" if nr >= 2 else "single"]
        region[0] += nr * count
        region[1] += max(0, nr - nh) * count
        region[2] += max(0, nh - nr) * count
        region[3] += (min(nr, nh) - correct) * count
        ov_ref += count * (nr >= 2)
        hyp_ov += count * (nh >= 2)
        ov_hit += count * (nr >= 2 and nh >= 2)
    parts["all"] = list(map(sum, zip(parts["single"], parts["overlap"])))
    labels = {ref_ids[r]: hyp_ids[h] if h is not None else None for r, h in mapping.items()}
    return ref_ids, hyp_ids, co, ref_time, labels, parts, ov_ref, hyp_ov, ov_hit


def score(ref: list[Segment], hyp: list[Segment], *, collar: float = 0.25,
          frame: float = 0.01) -> Score:
    refs, hyps, _, _, mapping, parts, *_ = _statistics(ref, hyp, frame, collar, legacy=True)
    return Score(*(v * frame for v in parts["all"]), len(refs), len(hyps), mapping)


# --- command line ------------------------------------------------------------

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--ref", type=Path, required=True)
    parser.add_argument("--hyp", type=Path, required=True)
    parser.add_argument("--collar", type=float, default=0.25, help="seconds, default 0.25")
    parser.add_argument("--frame", type=float, default=0.01, help="seconds, default 0.01")
    parser.add_argument("--json", action="store_true", help="print one JSON object")
    args = parser.parse_args(argv)

    result = score(read_segments(args.ref), read_segments(args.hyp),
                   collar=args.collar, frame=args.frame)
    if args.json:
        print(json.dumps(result.as_dict(), sort_keys=True))
    else:
        d = result.as_dict()
        print(f"DER       {d['der'] * 100:6.2f}%")
        print(f"  missed     {d['missed'] * 100:6.2f}%")
        print(f"  false alarm{d['false_alarm'] * 100:6.2f}%")
        print(f"  confusion  {d['confusion'] * 100:6.2f}%")
        print(f"speakers   ref {d['ref_speakers']}  hyp {d['hyp_speakers']}"
              f"   scored {d['scored_speech_s']:.1f} s, collar {args.collar} s")
        print(f"mapping    {d['mapping']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
