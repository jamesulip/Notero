# Taglish transcription speed on Apple M2 Pro

December 16, 2026 · Balanced model · [Per-recording results](asr-speed.tsv) · [Encoder check](encoder-speed.tsv)

**Decision.** Keep prediction reuse in the optional **Tagalog + English**
mode. Keep **Tagalog / Taglish** as the default, with prediction reuse
disabled. Both modes now read the original window's audio once for retries.

## Results

The final engine decoded 12 minutes and 3 seconds of bilingual test audio
in 65.33 seconds. It used 20.7% less time than the original engine on
the same seven files, with 194 versus 195 word errors on the 927 scored
words. No windows were dropped. This comparison reuses the original
baseline. The reversed-order replay below has a separate baseline.

| Comparison | Before | After | Time change | Identical text | Story WER |
| --- | ---: | ---: | ---: | ---: | ---: |
| Bilingual, final build | 82.38 s | 65.33 s | -20.7% | 5/7 | 21.04% → 20.93% |
| Bilingual, first run | 82.38 s | 61.31 s | -25.6% | 5/7 | 21.04% → 20.71% |
| Default, all recordings | 238.60 s | 221.57 s | -7.1% | 14/23 | 23.54% → 24.41% |
| Default, podcasts | 78.74 s | 79.97 s | +1.6% | 10/13 | — |
| Default, stories | 159.86 s | 141.60 s | -11.4% | 4/10 | 23.54% → 24.41% |
| Bilingual, reversed order | 46.71 s | 35.42 s | -24.2% | 3/4 | 19.54% → 19.54% |
| Default, three selected clips | 22.17 s | 23.18 s | +4.6% | 0/3 | — |
| Default, two selected stories | 40.21 s | 37.61 s | -6.5% | 0/2 | 30.93% → 32.18% |

All comparisons in the table except the final-build row tested a version
that enabled reuse in both modes. The default-mode results describe the
experiment we rejected. The podcast and story rows break down the same
23 recordings. The replay rows repeat subsets. Do not add these times.

**Bilingual.** All seven files decoded faster on the first run. Both builds
made 42 recognition requests and chose the same languages for all 36
windows. The three transcribed stories had 195 versus 192 errors out of
927 reference words. The four conversational clips have no human reference.
The four-file replay reversed build order and saved 24.2% with 120 errors
in each build on 614 words. This supports a speed improvement. It does
not establish an improvement in recognition accuracy.

**Why the default stays uncached.** Across 39 minutes and 25 seconds of
recordings the first comparison saved 17.03 seconds, but errors on the
ten stories rose from 699 to 725 out of 2,970 words. SR_5M21 and SR_10F23
accounted for 24 of the 26 extra errors. A replay of those two in reverse
order produced 197 versus 205 errors. The three podcast clips whose text
changed were slower as a group on both runs.

WhisperKit samples randomly on some retries. It can change the decoded
text and the number of attempts between runs of the same binary. The tests
cannot isolate the cause of the extra errors. In default mode the benefit
depends on retries, while in bilingual mode the language check itself
regularly duplicates work. The final build avoids retaining an encoder
prediction for single-language and automatic modes. We did not measure
the audio-buffer change in isolation.

**Encoder check.** For two passes over the same 28 seconds per file, the
number of model invocations fell from 46 to 23. Time fell from 18.38 s to
9.32 s across all 23 files. Raw output hashes matched in every pair.
This 49.3% reduction covers feature extraction and encoding only.

**Rejected experiment.** The original Swift PCM conversion took a median
0.96 ms to convert the 13 podcast excerpts in 28-second blocks. A hand-written
SIMD loop took 1.20 ms and a two-pass vDSP implementation took 1.60 ms in
the same nine-rotation microbenchmark. All three produced equal samples.
We kept the original conversion.

## What changed

WhisperKit 1.1.0 encodes the audio before deciding which language to
use. It ordinarily repeats the same encoder pass to transcribe the words.
In Tagalog + English the engine keeps one prediction for the current window. It reuses it
only when the encoder instance, shape, strides, numeric type and input bytes
all match. This includes alignment padding. A difference in padding can
cause an extra encode. The initial implementation assumed contiguous rows
and saved no calls on this Mac. Core ML stores 3,000 mel values per row
at a stride of 3,008. The revised check handles that layout.

The original PCM is read once for a window. It can feed the initial decode,
lead-in attempts and the first sampled retry. Adding a lead-in or widening
the window still requires a fresh prediction. A new window gets a new
cache. The decoder, language decision, retry order, quality gates, speech
boundaries, timestamps and speaker models are unchanged. There is no
on-disk cache. One feature snapshot and encoder output may remain live
until retries finish. Peak memory on long meetings was not measured.

## Recordings and method

- [13 podcast episodes](overlap-results.tsv) from three shows, each cut to
  the first uninterrupted minute of its existing 03:00–08:00 excerpt.
  [Source details](TAGLISH-SPEAKERS.md) and [three additional episodes](OVERLAP.md)
  identify the publishers. These are conversational recordings with variable
  language mix. The excerpts lack human transcripts. Text digests here check
  repeatability only.
- The ten complete [CEnTaCS stories](BILINGUAL.md) used previously, with
  2,970 human reference words. These are development recordings. The same
  recording can occur in multiple runs. No synthesized audio, concatenation
  or generated transcripts were used as reference data.
- Default mode used all 23 files once per build. The bilingual comparison
  used the first four podcast clips and the first three stories. A second
  bilingual comparison used the first two of each, optimized build first.
  After inspecting the results, we rechecked the three podcast clips
  whose text changed and the two stories with the largest error increases
  in default mode, optimized build first. These are selected replays.
  Keep these separate when counting unique minutes. The bilingual sample
  is too small to estimate performance on arbitrary meetings.
- Apple M2 Pro, 16 GB, macOS 26.6.2, Xcode 27.3, release optimization,
  Balanced (large-v3-turbo, September 2024). Both binaries used the same
  local models with networking disabled. The baseline was built from the
  local code immediately before the optimization, including prior Taglish
  and overlap changes. Baseline order was podcasts, stories, bilingual.
  Optimized order was bilingual, podcasts, stories. The final build
  restricted prediction reuse to bilingual mode and reran the seven-file
  bilingual manifest with the version of the runner included here. No two transcription
  runs shared the accelerator at once. Background activity, including
  compilation during part of the baseline, was not controlled.
- The monotonic timer covers offline recognition, language detection and
  retries. It excludes model load, conversion to a working WAV,
  voice activity detection, speaker labeling, scoring and UI. Each file
  contributes its elapsed milliseconds to the total. Word error rate is
  total substitutions, deletions and insertions divided by reference
  words, scored with Notero’s default policy. A dropped window is one with
  no retained tokens. This count cannot detect every missed word.
- The separate encoder check takes the first 28 seconds of each recording
  and computes the spectrogram and encoded features twice per arm. Order
  alternates by file, after one warm-up pass. The comparison is over raw
  encoder output bytes before token decoding. Hashing is outside the timer.
  See [per-file encoder results](encoder-speed.tsv).

## Reproduction

Follow [the bilingual build instructions](BILINGUAL.md) to build the runner
against each engine revision. Use tab-separated rows with dataset, relative
WAV path and human reference text. Use a single `-` for unscored podcast
clips. The [measurement table](asr-speed.tsv) gives the manifest order and
recording IDs for each group. Use the same models directory in each run.

```sh
"$data/bench" "$data/models" "$data/pod.tsv" --speed tl
"$data/bench" "$data/models" "$data/story.tsv" --speed tl
"$data/bench" "$data/models" "$data/mix.tsv" --speed tl-en
"$data/bench" "$data/models" "$data/sample.tsv" --speed tl-en
"$data/bench" "$data/models" "$data/retry.tsv" --speed tl
"$data/bench" "$data/models" "$data/check.tsv" --speed tl
```

The `calls` column counts recognition requests, including retries. The
`repeats` column counts consecutive requests with identical PCM. Neither
column measures encoder invocations inside a request. Hashes cover the
merged text, excluding word times. The `routes` column records the language
reported for each window.

For the isolated encoder check, use the same Swift compiler command with
`bench/encoder.swift app/Sources/TranscriberEngine/WindowEncoder.swift` in
place of `bench/bilingual.swift` and output to `"$data/encoder"`. Concatenate
the podcast and story manifest rows into `all.tsv`, leaving the audio files
separate, and run `"$data/encoder" "$data/models" "$data/all.tsv"`.
