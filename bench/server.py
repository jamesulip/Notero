"""Local server microbenchmarks without model weights, sockets or user data.

Run python bench/server.py. Use --root DIR to measure an older source tree.
"""

import argparse
import asyncio
import logging
import sys
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory
from time import perf_counter
from timeit import repeat


async def measure(label, action, iterations):
    samples = []
    for _ in range(7):
        start = perf_counter()
        for _ in range(iterations):
            await action()
        samples.append((perf_counter() - start) / iterations)
    print(f"{label}: {median(samples) * 1e6:.2f} us")


async def benchmark(root):
    sys.path.insert(0, str(root.resolve()))
    from server import main
    from server.cleanup import CleanupStats, similarity
    from server.session import Session
    from server.store import Store

    logging.getLogger("asr.server").setLevel(logging.WARNING)
    for n in (1, 5, 20):
        raw = "Ang problema kasih hindi pa tapos. " * n
        for candidate in (raw.upper(), raw.replace("kasih", "kasi")):
            samples = repeat(lambda: similarity(raw, candidate), number=10, repeat=7)
            kind = "case" if len(raw) == len(candidate) else "spelling"
            print(f"similarity {kind}, {len(raw)} chars: {median(samples) / 10 * 1e6:.2f} us")

    async def send(_):
        pass

    pipeline = main.Pipeline(Session("bench"), send, vad=object())
    pipeline.segments = [{"id": i} for i in range(1, 10_001)]
    await measure("replay 3 of 10000 finals", lambda: pipeline.replay(9997), 1000)

    # Alternate valid writes so every call updates all rows. The real handler
    # reads the transcript and persists a precomputed set of cleanup results.
    def clean(segments, vocabulary):
        return {s.id: None if s.text_clean else "Clean." for s in segments}, CleanupStats()

    with TemporaryDirectory() as directory:
        db = main.store = Store(Path(directory) / "bench.db")
        try:
            await db.create_session("bench", "tl", None, None)
            for i in range(1000):
                await db.add_segment("bench", i, i, i + 1, "clean")
            main.cleanup_engine.clean_segments = clean
            await measure("persist 1000 cleanups", lambda: main.run_cleanup("bench"), 1)
        finally:
            db.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    asyncio.run(benchmark(parser.parse_args().root))
