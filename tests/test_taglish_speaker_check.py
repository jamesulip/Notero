"""Scoring checks for optional independent speaker models. No model files required."""
import sys
from pathlib import Path

import pytest

np = pytest.importorskip("numpy")
pytest.importorskip("scipy")
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "eval"))
from taglish_speaker_check import score  # noqa: E402


def test_permuted_labels_overlap_and_gaps():
    spans = [
        dict(start=0, end=2, speaker="B"),
        dict(start=1, end=2, speaker="B"),  # duplicated label
        dict(start=1, end=4, speaker="A"),
        dict(start=4, end=5, speaker="B"),
    ]
    result = score(np.arange(6), np.array([0, 0, 1, 1, 1, 0]), spans)
    assert result == dict(points=6, missed=1, wrong=1, additional=1, labels=2)


def test_no_output_is_all_missed():
    result = score(np.arange(3), np.array([0, 1, 1]), [])
    assert result == dict(points=3, missed=3, wrong=0, additional=0, labels=0)


def test_one_voice_cannot_match_two_people():
    spans = [dict(start=0, end=5, speaker="only")]
    assert score(np.arange(5), np.array([0, 1, 1, 0, 1]), spans)["wrong"] == 2
