"""Independent scalar oracles for the shared scorers. No models or third-party libraries."""
import itertools
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "eval"))

import der
import diarization_metrics as metrics
import langscore
import live_latency_lib
import score
import taxonomy


def path(a, b, order):
    """Full-table dynamic programming, including all three historical tie policies."""
    n, m = len(a), len(b)
    d = [list(range(m + 1))] + [[i] for i in range(1, n + 1)]
    for i, x in enumerate(a, 1):
        for j, y in enumerate(b, 1):
            d[i].append(min(d[i-1][j-1] + (x != y), d[i-1][j] + 1, d[i][j-1] + 1))
    ops = []
    while n or m:
        if n and m and a[n-1] == b[m-1]:
            n, m = n - 1, m - 1
            ops.append(("eq", n, m))
            continue
        for op in order:
            r, h = n - (op != "ins"), m - (op != "del")
            if r >= 0 and h >= 0 and d[r][h] + 1 == d[n][m]:
                ops.append((op, None if op == "ins" else r, None if op == "del" else h))
                n, m = r, h
                break
    return ops[::-1]


def test_exact_paths_including_ties_and_checkpoint_boundaries():
    # d172b04 and 4b6d86c: the reported error category depends on the actual
    # alignment, so a distance-only comparison misses real regressions.
    small = [p for n in range(6) for p in itertools.product("ab", repeat=n)]
    rng = random.Random(0xD172B04)
    long = [(rng.choices("abc", k=n), rng.choices("abc", k=m))
            for n, m in [(255, 32), (256, 33), (257, 258), (643, 257), (11, 1200)]]
    for a, b in itertools.chain(itertools.product(small, repeat=2), long):
        for tie, order in taxonomy.TIE_BREAKS.items():
            expected = path(a, b, order)
            assert taxonomy.align(a, b, tie) == expected
            if tie == "default":
                assert langscore.align(a, b) == expected
                assert live_latency_lib.align(a, b) == [
                    ("ok" if op == "eq" else op, i, j) for op, i, j in expected]
                counts = tuple(sum(op == kind for op, _, _ in expected) for kind in order)
                assert score.levenshtein(a, b) == counts
                assert score.edit_distance(a, b) == sum(counts)


def assignments(co):
    n, m = len(co), len(co[0])
    for choice in itertools.product([*range(m), None], repeat=n):
        used = [h for h in choice if h is not None]
        if len(set(used)) != len(used):
            continue
        total = sum(co[r][h] for r, h in enumerate(choice) if h is not None)
        # Reconstruct the old subset scorer's strict > update order.
        mask = sum(1 << r for r, h in enumerate(choice) if h is not None)
        trace = tuple(choice.index(h) if h in used else n for h in reversed(range(m)))
        yield (total, -len(used), -mask, trace), choice


def test_hungarian_assignment_preserves_both_mapping_tie_rules():
    rng = random.Random(0xB35AD60)
    for n, m in itertools.product(range(1, 5), range(5)):
        for _ in range(20):
            co = [[rng.randrange(3) for _ in range(m)] for _ in range(n)]
            for legacy in (True, False):
                key = (lambda pair: pair[0][0]) if legacy else (lambda pair: pair[0])
                _, expected = max(assignments(co), key=key)
                assert der.optimal_mapping(co, legacy=legacy) == dict(enumerate(expected))
    many = [[int(i == j) for j in range(32)] for i in range(32)]
    assert metrics.optimal_mapping(many) == {i: i for i in range(32)}


def test_run_lengths_equal_direct_frame_membership():
    rng = random.Random(0x6C0C9B5)
    for _ in range(300):
        frame = rng.choice([.01, .02, .125])
        collar = rng.choice([0, .005, .03, .25])
        skip = rng.choice([True, False])

        def sample():
            return [der.Segment(i * .005, (i + rng.randrange(61)) * .005, rng.choice("abc"))
                    for i in rng.choices(range(-12, 150), k=rng.randrange(12))]

        ref, hyp = sample(), sample()
        labels = sorted({s.speaker for s in ref}), sorted({s.speaker for s in hyp})
        runs = der._frame_counts(ref, hyp, *labels, frame, collar, skip)
        expected = {}
        for i in range(int(max([0] + [s.end for s in ref + hyp]) / frame) + 1):
            t = (i + .5) * frame
            if any(e - collar <= t < e + collar for s in ref for e in (s.start, s.end)):
                continue
            rs, hs = (frozenset(ids.index(s.speaker) for s in turns if s.start <= t < s.end)
                      for ids, turns in zip(labels, (ref, hyp)))
            if (skip and len(rs) > 1) or not (rs or hs):
                continue
            expected[rs, hs] = expected.get((rs, hs), 0) + 1
        runs.pop((frozenset(), frozenset()), None)
        assert runs == expected
