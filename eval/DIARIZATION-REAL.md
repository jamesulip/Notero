# Diarization on real Taglish and English audio

December 16, 2026 · Apple M2 Pro · Accurate mode · [Per-recording measurements](diarization-real.tsv)

The later [multi-speaker evaluation](TAGLISH-SPEAKERS.md) uses this version as
its baseline and tests a change to speaker assignment.

The revised engine recovered 88.03 seconds of annotated Taglish speech and
added 6.92 seconds of false alarms across 54 min 54 s of recordings. The gain
comes from detecting speech. The Taglish files each have just one annotated
narrator, so this test cannot show how well two Taglish speakers are separated.

| Recordings | Files | Original DER | Revised DER | Correct speaker counts, both runs |
| --- | ---: | ---: | ---: | ---: |
| Taglish development | 10 | 12.04% | 8.08% | 9/10 |
| Taglish confirmation | 10 | 12.00% | 7.44% | 10/10 |
| All Taglish stories | 20 | 12.02% | 7.74% | 19/20 |
| English AMI meetings | 4 | 24.54% | 23.66% | 1/4 |

Diarization error rate (DER) is the sum of missed speech, false alarms and
time attributed to the wrong person, divided by scored reference speaker time.
The table pools durations across files. Lower is better.

| Set | Missed speech | False alarms | Wrong speaker | DER with no boundary tolerance |
| --- | ---: | ---: | ---: | ---: |
| Taglish | 9.60% → 4.95% | 2.42% → 2.79% | 0% → 0% | 20.91% → 16.43% |
| English | 15.97% → 14.77% | 1.58% → 1.64% | 6.99% → 7.24% | 32.19% → 31.12% |

- DER fell on 19 stories. SR_15F27 rose from 7.57% to 7.59%. The extra
  voice in SR_4F23 falls in gaps in the annotations. Its source is unresolved.
- On the confirmation set the decrease was 4.56 percentage points. The 95%
  bootstrap interval is 2.46–6.91 points, using 10,000 paired resamples of
  whole files with Python’s `random.Random(20261216).choices`. This estimates
  variation across the sampled narrators. It excludes variation across runs.
- All four English meetings had lower DER and more wrong-speaker time.
  Six reference speakers remained involved in merges. The engine estimated
  4, 5, 6 and 3 speakers for the four meetings in filename order. Each had four.
- The [Liva AI conversational sample](https://huggingface.co/datasets/liva-ai/code-switching-asr)
  returned HTTP 401. No new result is available on overlapping Taglish voices.
  The [November results](../docs/DIARIZATION.md) used a different run and set of files.

## What changed

Accurate mode now keeps fragments as short as 0.6 s, including fragments
at 10 s segmentation boundaries. Fast mode retains the 1.0 s minimum.
On the ten development files, first-pass minimums of 1.0, 0.8 and 0.6 s
scored 12.04%, 9.32% and 8.08% DER respectively. We selected 0.6 s before
evaluating the change on the ten confirmation files. The original results
were already available. The second pass still requires 2 s to add another
speaker. No model weights changed.

The engine clips padded output to the input window and keeps tails of up to
one second after a ten-minute split with the preceding ten seconds of audio.
When a turn has no usable voice embedding, it inherits a label only if all
successfully clustered turns for that first-pass voice agree. Otherwise the
original label stays. These safeguards have separate regression tests. The
benchmark measures the combined change.

Room and call tracks now share only model weights. In a separate Fast mode
check, running SR_1M20 then SR_3F21 on the same engine previously started the
second recording at raw speaker ID 3. With independent speaker databases
both start at ID 1. The single-file benchmark cannot measure this fix.

## Inputs and scoring

- Aaron Santa Maria and Renata Enghels, [CEnTaCS](https://doi.org/10.17605/OSF.IO/KH862),
  CC BY 4.0. Original WAV and TXT files verified against OSF SHA-256 values.
  The development files cover participants 1–10 and the confirmation files
  cover 11–18, 20 and 21. English use varies. The 896 numbered utterances
  supply the narrator intervals. They can include pauses or omit other voices.
- [AMI Meeting Corpus](https://huggingface.co/datasets/FluidInference/ami-corpus-mirror/tree/722d8891643e1e4dc62cfd0d198fa05a1646c3cc/sdm),
  University of Edinburgh et al., CC BY 4.0. Four mixed-headset WAVs, 86 min 21 s.
  Their hashes match the [earlier manifest](baselines/diarization-2026-11-02/manifest-ami.json).
  References are the [AMI test RTTMs](https://github.com/pyannote/AMI-diarization-setup/tree/67c2d539286e89f68952d5dcf83912bd9f01dfae/only_words/rttms/test).
- All inputs were whole human recordings. No voices were generated or spliced.
  The original harness hardcoded the synthetic flag to true for every input.
  The revised harness accepts `--real-audio` to mark these recordings correctly.
- FluidAudio 0.15.6 with pyannote segmentation and WeSpeaker embeddings.
  One release process per recording with network access denied, no headcount
  hint, transcription or separate voice activity detector. Timings exclude
  preparation and come from single passes under varying load. They do not
  establish a speed change.
- [Scoring](diarization_metrics.py) uses 10 ms frames, includes overlap and
  excludes 250 ms on each side of each reference boundary. Speaker mapping
  is one-to-one within each file. Counts include output speakers with at least
  one second of audio. No invalid timestamps were found. DER columns in the
  TSV are fractions, and durations ending in `_s` are seconds.

## Reproduce

Build the release `diarbench` product in `app` at `6dc9746` for the original engine
and with the local changes for the revision. Supply the same original WAV and
model directory to both binaries. Omit `--real-audio` for the old binary.
For a CEnTaCS transcript, run this from the repository root with `TXT` and `RTTM`
set to the input and output paths.

```sh
PYTHONPATH=eval python3 - "$TXT" "$RTTM" <<'PY'
import re, sys
from pathlib import Path
import der

def seconds(value):
    h, m, s = map(float, value.split(":"))
    return h * 3600 + m * 60 + s

src, out = map(Path, sys.argv[1:])
text = src.read_text(encoding="utf-8-sig")
times = re.findall(r"(\d\d:\d\d:\d\d\.\d+)\s+-\s+(\d\d:\d\d:\d\d\.\d+)", text)
assert times and len(times) == len(re.findall(r"^\d+\s+\d+[MF]\d+\s+", text, re.M))
der.write_rttm([der.Segment(seconds(a), seconds(b), "narrator") for a, b in times], out, src.stem)
PY
```

```sh
app/.build/release/diarbench --real-audio --mode accurate --audio "$WAV" --models "$MODELS" --json "$OUT"
python3 eval/diarization_metrics.py --ref "$RTTM" --hyp "$OUT"
NOTERO_CENTACS_AUDIO="$WAV_DIR" NOTERO_DIARIZATION_MODELS="$MODELS" \
  swift test --package-path app --filter DiarizationLaneTests
```
