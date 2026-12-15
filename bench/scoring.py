"""Synthetic, deterministic CPU benchmarks for Notero's offline scorers."""
import argparse
import hashlib
import random
import statistics
import sys
import timeit
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
parser.add_argument("--repeat", type=int, default=5)
args = parser.parse_args()
sys.path.insert(0, str(args.root.resolve() / "eval"))

import der
import diarization_metrics
import fleurs_eval
import langscore
import live_latency_lib
import score
import taxonomy


def measure(name, run):
    digest = hashlib.sha256(repr(run()).encode()).hexdigest()[:12]
    times = timeit.repeat(run, number=1, repeat=args.repeat)
    print(f"{name:20} {statistics.median(times)*1000:10.3f} ms  {digest}", flush=True)


rng = random.Random(2753)
words = [str(rng.randrange(250)) for _ in range(1500)]
hyp = [w if rng.random() < .85 else "edit" for w in words if rng.random() > .05]
a, b = " ".join(words), " ".join(hyp)
ref = [der.Segment(i, i + 6, str(i % 6)) for i in range(0, 3600, 7)]
spans = [der.Segment(s.start + .4, s.end + .2, s.speaker) for s in ref]
measure("Word errors", lambda: score.levenshtein(words, hyp))
measure("Language alignment", lambda: langscore.align(words, hyp))
measure("Live alignment", lambda: live_latency_lib.align(words, hyp))
measure("Taxonomy alignment", lambda: taxonomy.align(words, hyp, "ins-del-sub"))
measure("Character errors", lambda: fleurs_eval.edit_distance(a, b))
measure("DER, 1 h", lambda: der.score(ref, spans).as_dict())
measure("Speaker metrics, 1 h", lambda: diarization_metrics.evaluate(ref, spans))
