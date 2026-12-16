# Tagalog + English on real speech

The app keeps Tagalog / Taglish as the default. The optional bilingual mode is
available in General settings, in the welcome dialog and as `--language tl-en`.
The same language check runs for each offline window and live hop. It selects
one decoder language for the window. It does not label individual words.

## Decision and results, 2026-12-16

**Keep Tagalog / Taglish as the default.** The bilingual setting remains
experimental. On 58 recordings (37 min 14 s), the language switch added
processing time without a demonstrated accuracy gain. No offline speech
window was dropped in any pass. [Per-file error counts and timings](bilingual-scores.tsv)
contain no audio or transcript text.

| Speech | Files | Words | Forced Tagalog WER | First bilingual WER | Revised bilingual WER |
| --- | ---: | ---: | ---: | ---: | ---: |
| Read Filipino | 24 | 576 | 11.11% | 11.11% | 11.11% |
| Read US English | 24 | 615 | 6.18% | 6.18% | 6.18% |
| Taglish retelling | 10 | 2,970 | 26.09% | 35.15% | 26.20% |

Forced English also scored 6.18% on the English clips. The revised mode
chose the expected language on all 48 read clips. On the stories, the number
of windows reporting English fell from 22 to 10 of 73. The revised mode
improved two stories, tied three and worsened five relative to the default.
On SR_10F23 it still made 151 errors against 105. SR_2F20 recovered from
78 to 50 errors, matching the default.

The paired difference on stories was +0.10 percentage points (95% bootstrap
interval −7.35 to +5.13, 10,000 whole-story resamples, seed 20261216).
This interval omits variation between decodes. In particular, SR_5M21 went
from 165 errors in the baseline to 86 with bilingual mode, despite selecting
Tagalog throughout. A separate baseline replay gave 88 errors (63 substitutions,
19 deletions and 6 insertions). That replay is excluded from the table.
The apparent gain on that file cannot reliably be attributed to switching.

On the 16 GB M2 Pro, summed decode time was 251.93 s with forced Tagalog
and 300.60 s with the revised mode. These are observations from this run,
with different background load. A controlled speed comparison remains open.

With network access denied, live replay of FLEURS 3122393614825539390 and
15820671163473629623 and the original SR_2F20 passage (75.988–101.164 s)
scored 0/13, 4/31 and 11/54 word errors respectively. All three preserved
committed text and reported zero dropped hops. Replay waited for each decode.
This does not measure real-time microphone latency.

## What was compared

The comparison uses Notero's Balanced model (Whisper large-v3-turbo, Argmax
revision `0f63a7800b00dd0226abd051b906c246e1907482`), WhisperKit 1.1.0 and
FluidAudio 0.15.6. Each recording was decoded once per setting with no vocabulary
prompt and no speaker identification. The default `tl` and new `tl-en` modes
use the same model, recording and speech windows. English recordings also get
a forced `en` pass. The order rotates across files. After reviewing failures
in the first pass, the guarded candidate ran separately on the same files
with network access denied. It reuses the original baseline scores.

The initial rule was set before scoring. Choose English for a winning English
token with probability at least 0.90, otherwise choose Tagalog. WhisperKit
provides a log probability for the winning token. The score is a model estimate
and has not been calibrated on meeting speech.

The first run exposed a translation in SR_2F20, from 75.988 to 101.164 seconds.
An isolated replay produced English words with mean confidence 0.43 compared
with 0.79 in Tagalog. The revised mode retries English windows in Tagalog
when the English word confidence is missing or below 0.75, or a decoder
quality check fails. The nonempty retry wins if the English pass was empty
or its mean word confidence was lower. This was developed on these files,
so the rerun is a regression check. It cannot establish generalization to
other speakers. The two settings can also differ on the same language due
to random sampling during retries.

The benchmark uses the app's audio conversion, voice activity detection,
offline decoding and segment merger. The timer covers decoding, language
checks and retries. It excludes model loading, conversion, scoring and the
shared voice activity pass. Timing is approximate because some runs overlapped
other model compilation and playback checks. Word error rate (WER) is total substitutions,
deletions and insertions divided by total reference words under Notero's
standard scoring policy. The unit of evaluation is a full file.

## Recordings and attribution

- Conneau et al., [Google FLEURS](https://huggingface.co/datasets/google/fleurs),
  CC BY 4.0. The [Filipino](https://huggingface.co/datasets/google/fleurs/tree/main/data/fil_ph)
  and [US English](https://huggingface.co/datasets/google/fleurs/tree/main/data/en_us)
  test splits provided 24 recordings each. Sort rows by SHA-256 of the UTF-8
  line without its newline and take the first recording of each distinct
  sentence until 24. Reference text comes from the normalized transcript column.
- Aaron Santa Maria and Renata Enghels, [Corpus of English–Tagalog Code-switching](https://doi.org/10.17605/OSF.IO/KH862),
  OSF project kh862, CC BY 4.0 as listed by OSF. Participants 1–10, one whole
  story per person. WAVs and TXT transcripts were verified against the OSF
  SHA-256 values. Only the numbered utterances enter the reference. The
  metadata header, speaker IDs, utterance numbers and timing lines are excluded.
  Speech is spontaneous story retelling. The amount of English varies by person.

These are original human recordings. No clips were combined or synthesized.
The two FLEURS splits contain read speech. The stories provide natural
switches, but no word-level language labels. These samples do not measure
overlapping speakers, meeting diarization or microphone performance.

## Reproduce on Apple Silicon

In a local directory outside version control, place the two FLEURS
`test.tsv` files and extracted `audio/test.tar.gz` contents under `fil_ph/`
and `en_us/` respectively, with WAVs under each `test/`. Put the matching
`SR_*.wav` and `SR_*.txt` files from the OSF Recordings and Transcripts
components in `centacs/`. Keep the data and generated manifest local.

Run from the repository root on the tested Xcode 27.3 toolchain. Set `data`
to the absolute path of that directory. The first run downloads models if
needed. The standalone runner uses the release objects produced by SwiftPM.

```sh
python3 eval/bilingual_manifest.py "$data" > "$data/manifest.tsv"
shasum -a 256 "$data/manifest.tsv"
swift build --package-path app -c release --product transcribe --disable-automatic-resolution
b=app/.build/release
f=app/.build/checkouts/FluidAudio/Sources
swiftc -parse-as-library -O -target arm64-apple-macos15.0 \
  -I "$b" -I "$f/MachTaskSelfWrapper/include" -I "$f/FastClusterWrapper/include" \
  -I "$b/include" "$b"/*.o -L "$b" -ltext_processing_rs -lc++ -framework Accelerate \
  bench/bilingual.swift -o "$data/bench"
"$data/bench" "$data/models" "$data/manifest.tsv" > "$data/results.tsv"
```

The expected manifest SHA-256 is
`5ebe9f7860809fb2874812f276fc569d439b8c311a889dcf17c8ef11b4cb17b4`.
The current runner tests the guarded mode. Add `--candidate-only` after
the manifest to rerun only that mode. Sampling on retries can change the
results on a subsequent pass.
