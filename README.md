# Notero

**Record meetings, transcribe Taglish and take timestamped notes on your Mac.**
Notero is a native SwiftUI app for Apple silicon. Speech recognition and speaker
identification run locally. You don’t need an account, API key or server.

[Download for macOS](https://github.com/jamesulip/Notero/releases/latest) ·
[User guide](docs/USAGE.md) · [What’s new in 1.3.1](CHANGELOG.md) ·
[Build from source](#build-from-source)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/sidebar-dark.png">
  <img src="docs/images/sidebar-light.png" alt="Recordings grouped by date with Packaging review selected and starred" width="32%" align="top">
</picture>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/transcript-dark.png">
  <img src="docs/images/transcript-light.png" alt="Packaging review transcript showing three speakers, timestamps and the highlighted current turn" width="65%" align="top">
</picture>

*SwiftUI previews from the 1.3.0 workspace. The names and conversation are examples.*

## Get started

1. **Install.** Download the Notero ZIP from [Releases](https://github.com/jamesulip/Notero/releases/latest),
   unpack it and move **Notero.app** to Applications. You need an Apple silicon
   Mac with macOS 15 or later. The app is ad-hoc signed and not notarized.
   macOS may block the first launch.
2. **Choose a language.** Open **Settings → General → Language**. Leave
   **Tagalog / Taglish** selected if you often switch languages within a sentence.
   Try **Tagalog + English** for longer stretches in each language.
3. **Start a recording** with **⌘R** or drop an audio or video file onto
   the window or Dock icon. **⌘O** opens the file picker. Notero accepts MP3,
   WAV, M4A, AIFF, MP4 and MOV.
4. **Review the transcript.** Click a speaker turn to jump to its audio.
   Double-click to edit. Use **⌘E** to export the revision you’re viewing
   as TXT, Markdown, SRT, VTT or JSON.

The first model download requires internet access and about 1.9 GB of disk
space. Once the models are on your Mac, you can transcribe offline.

## While you record

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/recording-dark.png">
  <img src="docs/images/recording-light.png" alt="Recording at 42 seconds with a level meter, Mute, Pause, Stop, Bookmark and the optional live transcript" width="568">
</picture>

The recording screen keeps the timer, audio level and controls above the
live transcript. By default, transcription starts when you stop. Turn on
**Settings → General → Show text while you record** to follow along live.
The final pass processes the entire recording.

| Action | Shortcut | What happens |
| --- | --- | --- |
| Pause or resume | ⇧⌘P | A break takes no space in the audio or transcript timeline. |
| Mute | Click **Mute** | The clock keeps running while Notero records silence. |
| Bookmark | ⌘B | Mark a moment during recording or playback. |
| Stop | ⌘. | Finish the recording and start the final transcript. |

## Find a moment and take notes

- **Sidebar.** Browse recordings, meetings and notes by date. Stars mark
  favorites. The magnifying glass opens library search.
- **Search.** Press **⇧⌘F** to search titles, transcripts, notes and bookmarks.
  Filter by result type, or use **⌘F** to find words in the current transcript.
- **Playback.** The current turn is highlighted. Use **⌘[** and **⌘]** to
  move between turns, or jump ten seconds backward or forward in the player.
- **Speakers.** Rename a speaker, merge duplicate labels or reassign a turn.
  Check short replies and overlapping speech against the recording before
  attributing a quote.
- **Meeting notes.** Save a selection as a key point, decision, action item,
  question or follow-up. Each item links back to its source in the transcript.

**Simple** mode is the default. Click the mode name at the bottom of the
sidebar or press **⌥⌘A** to switch to **Advanced** for model tiers, audio
controls, benchmarks and transcript revisions. The library stays the same.
Buttons use native glass styles on macOS 26 and bordered styles on macOS 15.

## Tagalog and English

Notero offers 15 languages, automatic detection and an experimental
**Tagalog + English** setting. The bilingual setting chooses a language for
each stretch of speech. It can miss a switch in the middle of a sentence.
For a meeting entirely in English, select **English**.

On an M2 Pro with the Balanced model, bilingual decoding took **65.33 seconds**
for 12 minutes and 3 seconds of real audio across seven recordings. The same
files took 82.38 seconds before encoder reuse. The 20.7% reduction covers
decoding and retries. It excludes model loading, speech detection and speaker
labeling. On the three stories with human transcripts, the word error rate
was 20.93% versus 21.04% before. The other four clips have no human transcript.

We kept encoder reuse off for the default Tagalog / Taglish mode after a trial
produced more word errors. Accurate speaker detection now picks up more
short replies and overlapping speech, but can mark extra overlap.

[Transcription measurements](eval/ASR-SPEED.md) ·
[Language selection](eval/BILINGUAL.md) ·
[Speaker evaluation](eval/TAGLISH-SPEAKERS.md) ·
[Overlapping speech](eval/OVERLAP.md)

## Privacy and updates

Audio, transcripts and notes stay on your Mac. Notero downloads models from
Hugging Face and has no telemetry or cloud transcription. The library lives in
`~/Library/Application Support/Transcriber/`. The app does not add its own
storage encryption. See [Security](SECURITY.md) for details.

To update, quit Notero and replace the app in Applications with the new copy
from [Releases](https://github.com/jamesulip/Notero/releases). This preserves
your library. macOS may ask for audio permissions again.

## Build from source

Install Xcode 26 or later and run these commands from the repository root.

```bash
cd app
./build-app.sh
open Notero.app
```

The script assembles the app bundle with the permission descriptions macOS
needs for audio capture. The first build downloads Swift package dependencies.
Run `swift test` from the same directory to test the native app.

## Documentation

| Guide | What you’ll find |
| --- | --- |
| [Usage](docs/USAGE.md) | Recording, editing, notes, export and keyboard shortcuts |
| [Models](docs/MODELS.md) | Languages, model choices, downloads and disk use |
| [Command line](docs/CLI.md) | Transcribe files and run evaluations from Terminal |
| [Benchmarks](docs/BENCHMARKS.md) | Speed, accuracy and memory measurements |
| [Architecture](docs/ARCHITECTURE.md) | SwiftUI, SwiftData, the audio pipeline, WhisperKit and FluidAudio |
| [Development](docs/DEVELOPMENT.md) | Tests, scripts and continuous integration |
| [Engineering findings](docs/FINDINGS.md) | Known failure modes and the experiments behind design decisions |
| [Release guide](docs/RELEASE.md) | Packaging, signing and publication |
| [Legacy server](docs/LEGACY-SERVER.md) | The earlier Python server and browser client |

## Contributing and license

Read [Contributing](CONTRIBUTING.md) before opening a pull request. Report
security issues [privately](SECURITY.md). **Never attach a real meeting
recording or transcript to a public issue.**

The code is [MIT licensed](LICENSE). Downloaded model weights carry their
publishers’ licenses. See [Models](docs/MODELS.md) before redistributing them.
