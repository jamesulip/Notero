"""Prepare the real-speech benchmark in BILINGUAL.md. No audio is modified."""

import hashlib
import re
import sys
from pathlib import Path


def fleurs(root: Path, name: str):
    """Select one recording per sentence in repeatable, shuffled order."""
    rows = (root / name / "test.tsv").read_text(encoding="utf-8").splitlines()
    seen = set()
    for row in sorted(rows, key=lambda line: hashlib.sha256(line.encode()).digest()):
        sentence, wav, _, reference, *_ = row.split("\t")
        if sentence not in seen:
            seen.add(sentence)
            yield name, f"{name}/test/{wav}", reference


def stories(root: Path):
    """Keep every utterance and exclude the header and paired timing lines."""
    for i in range(1, 11):
        path, = (root / "centacs").glob(f"SR_{i}[FM]*.txt")
        lines = path.read_text(encoding="utf-8-sig").splitlines()
        utterances = [m[1].strip() for line in lines
                      if (m := re.match(r"^\d+\s+\d+[MF]\d+\s+(.+)", line))]
        times = sum(bool(re.search(r"\d+:\d+:\d+\.\d+", line)) for line in lines)
        if not utterances or len(utterances) != times:
            raise ValueError(f"Check utterance and timestamp pairs in {path}")
        yield "centacs", f"centacs/{path.stem}.wav", " ".join(utterances)


def manifest(root: Path) -> str:
    tagalog, english = fleurs(root, "fil_ph"), fleurs(root, "en_us")
    rows = [row for _ in range(24) for row in (next(tagalog), next(english))]
    rows.extend(stories(root))
    for _, audio, reference in rows:
        if not (root / audio).is_file() or not reference.strip():
            raise ValueError(f"Missing recording or reference for {audio}")
    return "".join("\t".join(row) + "\n" for row in rows)


if __name__ == "__main__":
    print(manifest(Path(sys.argv[1])), end="")
