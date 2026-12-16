# Detecting simultaneous speakers

December 16, 2026 · Accurate mode · Apple M2 Pro · [Recording scores and sources](overlap-results.tsv)

## Results

On 13 real Taglish conversations, the new build matched 60.80 of the 232.74
seconds of overlap marked by Nemotron 3. The previous build matched 34.43 s.
Overlap time that the reference model did not mark also grew, from 14.85 s
to 26.89 s. These results measure agreement with an independent model. The
podcasts have no human speaker annotations.

| Recordings | Overlap recall | Precision | F1 | Error on overlapping speech |
| --- | ---: | ---: | ---: | ---: |
| Original 10 Taglish clips | 13.52% → 25.25% | 68.52% → 69.80% | 22.59% → 37.08% | 45.88% → 40.94% |
| Three new Taglish clips | 21.10% → 30.47% | 74.50% → 67.50% | 32.89% → 41.99% | 44.38% → 40.64% |
| All 13 Taglish clips | 14.79% → 26.12% | 69.87% → 69.34% | 24.42% → 37.95% | 45.63% → 40.89% |
| Four English meetings, human labels | 12.62% → 22.09% | 82.96% → 86.17% | 21.91% → 35.17% | 56.91% → 54.97% |

Matched overlap increased on ten Taglish clips and stayed flat on three.
The original ten include seven development and three reserved episodes.
Across the six reserved or new episodes, F1 rose from 31.59% to 40.77%,
while precision fell from 74.71% to 67.69%. The new episodes still feature
familiar hosts. These results do not establish accuracy in a new room.

**Detection and attribution are different.** On AMI the engine detected
60.69 additional seconds of true overlap. Wrong-speaker time during overlap
also increased from 97.23 to 131.07 speaker-seconds as previously missed
voices received labels. Overlap errors fell in aggregate. Standard overall
diarization error rate (DER) with a 250 ms collar fell from 23.22% to 22.78%.
On the same meetings the reference model itself had 46.25% overlap recall
and 91.83% precision against humans. Treat the podcast figures as estimates.

Across the 20 CEnTaCS stories with one annotated narrator, standard DER
rose from 7.74% to 7.77%. The engine marked 0.83 s more overlap in SR_4F23,
which already had an extra speaker in the baseline. The reference cannot
confirm a second voice. No recording changed its output speaker count, and
all revised timestamps were valid.

## Implementation

The [prior engine](TAGLISH-SPEAKERS.md) could assign two simultaneous
turns to one person when both voice embeddings picked up the louder voice.
Accurate mode now checks for two distinct first-pass voices that share
at least 250 ms and resolve to the same person. The shared label covers
the union. Only the intersection receives a second label, selected from
the other speakers already assigned in the recording using the shorter
turn's embedding. This preserves the solo parts, ordering, span IDs and
total speaker duration. The secondary label has no inherited confidence.

The initial trial reassigned the entire shorter turn, which could change
the label outside the overlap. The final rule limits that change to the
intersection. It skips three-way conflicts, missing embeddings, duplicate
first-pass voices and cases without another established speaker. Fast
mode and the model downloads used by the app are unchanged.

The check cannot recover a voice that the first pass failed to segment.
It can pick the wrong secondary speaker, especially with multiple candidates.
Transcript words still have one speaker each. This work does not separate
the waveform or generate an additional transcript for the quieter person.

## Reproduction

- Use the same WAVs as the [previous podcast comparison](TAGLISH-SPEAKERS.md)
  plus the 03:00–08:00 excerpts of [Psycho Friends Fixing the FOMO Crisis](https://podcasters.spotify.com/pod/show/wuwjs/episodes/Psycho-Friends-Fixing-the-FOMO-Crisis-e2vjk30),
  [Ang Tanging Pride na Di Dapat Lunukin](https://podcasters.spotify.com/pod/show/walangkwenta/episodes/Episode-5-Ang-Tanging-Pride-na-Di-Dapat-Lunukin-eg10ks)
  and [Growing Pains](https://podcasters.spotify.com/pod/show/taglish/episodes/Growing-Pains-eimpfm).
  All were real conversations converted to mono 16 kHz PCM. Verify the hashes
  in the TSV because publishers can change audio. No audio is distributed.
- The [AMI and CEnTaCS comparison](DIARIZATION-REAL.md) documents the other
  inputs. The baseline uses the stored release output from the previous speaker
  comparison on identical WAVs plus a run of that binary on the new clips.
  The revised binary ran once on every file. Both used the same tuning,
  no headcount, no ASR or separate VAD, and denied network access.
- Use [the experimental Nemotron 3 package](../docs/DIARIZATION.md) with
  FluidAudio 0.18.0 and the offline preset for the podcast reference only.
  Its model and dependencies are separate from the app. The earlier point
  sampling method selected a single voice and cannot measure overlap.
- The time unit is a 10 ms frame. Count two or more distinct active labels
  as overlap. Sum matched, detected and reference overlap durations across
  files. Recall is matched divided by reference, precision is matched divided
  by detected, and F1 is twice matched divided by the sum of detected and
  reference. The table uses zero boundary tolerance to include short replies.
  Its final column divides errors during overlap by reference speaker time
  during overlap, using one global one-to-one speaker mapping per file.
  The TSV includes both uncollared totals and the previous 250 ms scoring rule.

Run from the repository root with locally prepared models and a WAV.

```sh
experimental/nemotron3/.build/release/nemodiarbench --models "$NEMO_MODELS" --preset offline --audio "$WAV" --json reference.json
app/.build/release/diarbench --models "$MODELS" --mode accurate --real-audio --audio "$WAV" --json hypothesis.json
python3 eval/diarization_metrics.py --collar 0 --ref reference.json --hyp hypothesis.json
```
