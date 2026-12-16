# Who spoke in real Taglish conversations?

December 16, 2026 · Accurate mode · [Results and episode links](taglish-speakers.tsv)

For simultaneous voices, see the [separate overlap benchmark](OVERLAP.md).
It uses this version as its baseline.

## What changed

The previous Swift engine processed the longest turns first and kept the speaker
assignment it made at that point. A turn could remain assigned to the first
speaker even when the engine discovered a closer match later. Accurate mode now
compares each turn to the completed speaker profiles after any headcount
consolidation. It reuses the existing embeddings, so this costs a second set of
distance comparisons and temporary memory for the vectors. No extra inference
or new voice models are needed in the app. Fast mode is unchanged.

The baseline is the local [0.6 s version](DIARIZATION-REAL.md), including its
independent room and call speaker databases. Both builds used the same models,
no speaker-count hint and no separate transcription or VAD stage. We alternated
the order between clips and ran each release binary in a fresh process with
network access denied on an M2 Pro. Single-pass timings include system load.
We also tried a 0.35 s cutoff and joining nearby turns only after clustering.
Together those changes introduced a fifth speaker on the four-person EN2002b
meeting. We retained the original segmentation settings.

## Results

Across 50 minutes of audio, the two reference models agreed confidently at
3,769 of 5,484 voiced sample points. The revised engine disagreed with the
matched voice at 189 fewer points. This is a proxy for attribution quality.
It does not measure the true error rate on these conversations.

| Subset | Clips | Scored points | Wrong speaker before | Wrong speaker after |
| --- | ---: | ---: | ---: | ---: |
| Development | 7 | 2,656 | 491 (18.49%) | 323 (12.16%) |
| Held out | 3 | 1,113 | 271 (24.35%) | 250 (22.46%) |
| Combined | 10 | 3,769 | 762 (20.22%) | 573 (15.20%) |

Five excerpts improved, three tied and two regressed. Two development
excerpts accounted for 175 of the 189 net improvements. In the held-out
set, disagreements fell by seven on *Contractors Gone Wild* and by fourteen
on episode 3 of *Ang Walang Kwentang Podcast*. They were unchanged on
*Culture Shock*. Episode 3 still had 181 disagreements at 502 points.
The two regressions were *Performative Males and Fart Etiquette* (21 to 26)
and *Mga Kwentong Lasing* (140 to 143).

Both builds missed the same 283 points. Additional simultaneous labels fell
from 34 to 33. Output label counts were unchanged on all ten recordings.
Model agreement before the confidence filter ranged from 52.6% to 98.5%.
Restricting the analysis to the seven clips over 90% agreement gives 519
versus 327 disagreements at 3,121 points. This is a sensitivity check chosen
after scoring. All ten clips are included above.

## Checks with human annotations

We rescored the same files and references as the [previous evaluation](DIARIZATION-REAL.md),
using its 250 ms boundary tolerance. The four AMI meetings have human speaker
labels. The CEnTaCS transcripts identify one narrator per story.

| Set | DER before | DER after | Wrong-speaker time before | Wrong-speaker time after |
| --- | ---: | ---: | ---: | ---: |
| Four English AMI meetings | 23.66% | 23.22% | 250.05 s | 235.18 s |
| Twenty Taglish stories | 7.74% | 7.74% | 0 s | 0 s |

Most of the AMI improvement came from IS1009a (25.25% to 22.48% DER).
ES2004a regressed from 13.86% to 14.26%. Speaker counts remained wrong on
three meetings and six reference speakers remained involved in merges.
On the stories, false alarms rose by 0.01 s and missed speech was unchanged.
No revised file had invalid speaker timestamps.

## How to interpret the podcast scores

We used the 03:00–08:00 portion of ten episodes from
[Wake Up With Jim and Saab](https://anchor.fm/s/14e2ce6c/podcast/rss),
[Ang Walang Kwentang Podcast](https://anchor.fm/s/24274d08/podcast/rss) and
[Taglish](https://anchor.fm/s/2d1a8ad8/podcast/rss).
These are continuous excerpts of human conversation. We converted to 16 kHz
mono PCM and checked local transcripts for Tagalog and English. Code-switching
frequency varies. We excluded a solo episode and a dataset sample containing
only one side of a call. The TSV lists the publisher links and input hashes.
No audio, transcripts or voice embeddings are included.

The episodes lack human speaker timestamps. The proxy below checks whether
Notero agrees with two external voice models where those models agree with
each other. The two models can share mistakes, especially on overlapping speech.
We assumed the episode cast size for clustering the external models. Guests,
ads, absent hosts or only part of the cast speaking can make this assumption
wrong. The five-minute samples have repeated hosts. We reserved one additional
episode per show before testing the final change. This tests new speech from
the same shows, without establishing accuracy on new teams.

1. Sample 1.5 s windows every 0.5 s. Require at least 45 voiced 10 ms frames
   according to Praat. A window can still contain pauses and multiple voices.
2. Run CAMPPlus and TitaNet Small separately. For each model, cluster normalized
   embeddings with k-means using the assumed voice count. Match the models'
   cluster IDs one-to-one to maximize agreement. The TSV agreement column is
   the fraction of voiced windows where both models chose the same cluster.
3. Score only matching windows with a cosine similarity margin above 0.12 over
   the runner-up in both models. Use the midpoint once. The reference selection
   never uses Notero predictions. The overlapping windows are correlated, so
   these are neither independent trials nor measured seconds of error.
4. Map Notero's labels one-to-one to the selected reference labels separately
   for each recording and build. A missing output is a miss. An output without
   the matched reference speaker is a wrong-speaker point. Additional simultaneous
   labels are counted separately. The denominator is all selected points.
   Unselected speech, silence and the accuracy of overlap boundaries are outside
   the scope of this check. The counts cannot establish a Taglish DER.

## Reproduce locally

Use the same WAV for both builds and the [comparison script](taglish_speaker_check.py).
Each episode ID identifies the play URL in the corresponding publisher feed.
Audio edits or dynamic ad insertion may change a future download. Confirm the
WAV hash before comparing to the stored run. For the independent models, use
[the sherpa-onnx speaker model release](https://github.com/k2-fsa/sherpa-onnx/releases/tag/speaker-recongition-models).
The two ONNX files matched the release checksums. They are benchmark-only
dependencies. Keep them in a separate directory from Notero's own models.

```sh
python3 -m venv .speaker-check
.speaker-check/bin/python -m pip install numpy==2.5.5 scipy==1.18.1 soundfile==0.14.0 praat-parselmouth==0.4.7 sherpa-onnx==2.0.4
"$BEFORE" --mode accurate --real-audio --models "$MODELS" --audio "$WAV" --json before.json
"$AFTER" --mode accurate --real-audio --models "$MODELS" --audio "$WAV" --json after.json
.speaker-check/bin/python eval/taglish_speaker_check.py --models "$ONNX_DIR" --speakers "$CAST_SIZE" "$WAV" before.json after.json
```
