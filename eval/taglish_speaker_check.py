"""Compare diarbench output to independent voice-model agreement on real audio.

This measures agreement at selected time points, not diarization error rate.
See TAGLISH-SPEAKERS.md for the model files, assumptions and sample selection.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
from scipy.cluster.vq import kmeans
from scipy.optimize import linear_sum_assignment


def extract(audio: Path, models: Path):
    import parselmouth
    import sherpa_onnx
    import soundfile

    samples, rate = soundfile.read(audio, dtype="float32")
    if rate != 16000 or samples.ndim != 1 or len(samples) < 24000:
        raise ValueError("Expected a mono 16 kHz WAV of at least 1.5 seconds")
    pitch = parselmouth.Sound(samples, sampling_frequency=rate).to_pitch(
        time_step=0.01, pitch_floor=70, pitch_ceiling=415)
    voiced = pitch.xs()[pitch.selected_array["frequency"] > 0]
    windows = np.lib.stride_tricks.sliding_window_view(samples, 24000)[::8000]
    times = np.arange(len(windows)) * 0.5 + 0.75
    use = np.searchsorted(voiced, times + 0.75) - np.searchsorted(voiced, times - 0.75) >= 45
    vectors = []
    for name in ("3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx", "nemo_en_titanet_small.onnx"):
        model = sherpa_onnx.SpeakerEmbeddingExtractor(
            sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(models / name), num_threads=2))
        embeddings = []
        for window in windows[use]:
            stream = model.create_stream()
            stream.accept_waveform(rate, window)
            stream.input_finished()
            embeddings.append(model.compute(stream))
        vectors.append(np.asarray(embeddings))
    return times[use], vectors


def cluster(vectors, speakers):
    def unit(rows):
        return rows / np.maximum(1e-8, np.linalg.norm(rows, axis=1, keepdims=True))

    vectors = unit(vectors)
    centers, _ = kmeans(vectors, speakers, iter=25, seed=47)
    if len(centers) != speakers or speakers < 2:
        raise ValueError("Need at least two distinct speaker clusters")
    scores = vectors @ unit(centers).T
    ordered = np.sort(scores, axis=1)
    return scores.argmax(axis=1), ordered[:, -1] - ordered[:, -2] > 0.12


def indicators(labels):
    return np.unique(labels)[:, None] == labels


def consensus(times, vectors, speakers):
    (a, confident_a), (b, confident_b) = [cluster(v, speakers) for v in vectors]
    counts = indicators(a).astype(int) @ indicators(b).T
    rows, cols = linear_sum_assignment(-counts)
    if len(rows) != speakers:
        raise ValueError("Missing speaker in reference assignment")
    aligned = np.empty(speakers, dtype=int)
    aligned[cols] = rows
    agree = a == aligned[b]
    keep = agree & confident_a & confident_b
    if not keep.any():
        raise ValueError("No confident matches")
    return times[keep], a[keep], float(agree.mean())


def score(times, reference, spans):
    active = {}
    for span in spans:
        mask = (span["start"] <= times) & (times < span["end"])
        active.setdefault(span["speaker"], np.zeros(len(times), dtype=bool))[:] |= mask
    present = np.array(list(active.values()), dtype=bool).reshape(len(active), len(times))
    overlap = indicators(reference).astype(int) @ present.T
    rows, cols = linear_sum_assignment(-overlap)
    correct = int(overlap[rows, cols].sum())
    missed = int((~present.any(axis=0)).sum())
    return dict(points=len(times), missed=missed, wrong=len(times) - correct - missed,
                additional=int(np.maximum(present.sum(axis=0) - 1, 0).sum()), labels=len(active))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("wav", type=Path)
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--speakers", type=int, required=True)
    parser.add_argument("hypotheses", nargs="+", type=Path)
    args = parser.parse_args()
    times, reference, agreement = consensus(*extract(args.wav, args.models), args.speakers)
    print(f"Voice models agree on {agreement:.1%} of voiced windows before the margin filter")
    for file in args.hypotheses:
        print(file, score(times, reference, json.loads(file.read_text())["spans"]))
