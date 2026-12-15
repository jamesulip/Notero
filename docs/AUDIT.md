# Notero engineering audit · 15 December 2026

Baseline `05c27e62dc3d16edb9093e4b02c480d9b64f54f8` on an Apple M2 Pro, arm64, Swift 6.3.3, Python 3.13.18 and Node 24.19.0. Measurements reflect the local checkout. Model weights, recognition settings and database schemas are unchanged.

**Decision.** Several isolated CPU paths exceeded 100×. There is no measurement of a 100× improvement to a meeting, a live decode or the whole application. The runtime sources shrank by 27 physical lines, or 0.09%. The 50% target remains unmet. The most important changes prevent word loss, protect recordings and keep stale measurements out of comparisons. The full application still needs a build and a SwiftData test run with Xcode.

## Timings

All rows are synthetic, in milliseconds per operation. Each comparison uses the same inputs and driver on both versions. The Mac was shared with other builds and tests. These are local medians without confidence intervals. Very short operations are particularly sensitive to timer resolution. These workloads exclude inference, model loading and network time.

| Workload | Before | After | Speedup |
|---|---:|---:|---:|
| Swift speaker attribution, 12,000 segments × 12,000 spans | 1,952.461 | 15.521 | 125.8× |
| Merge two 5,000-segment lanes | 1,573.566 | 39.046 | 40.3× |
| Build 10 snippets from 24 known hits in long Unicode text, excluding search | 136.941 | 0.013 | ~10,500× |
| Swift word error rate, 6,000 words and one correction | 125.971 | 1.775 | 71.0× |
| Swift word error rate, 2,000 words with dense edits | 14.274 | 6.271 | 2.28× |
| Ring buffer, 20 simulated minutes | 159.481 | 8.440 | 18.9× |
| Energy voice activity detection, 20 simulated minutes | 22.811 | 19.160 | 1.19× |
| PCM encode, 30 seconds | 10.411 | 0.463 | 22.5× |
| PCM decode, 30 seconds | 0.295 | 0.029 | 10.2× |
| Waveform from a 30-minute mapped file | 91.851 | 3.942 | 23.3× |
| Voice clustering, 12,000 turns and 12 voices | 46.832 | 30.071 | 1.56× |
| Cleanup spelling similarity, 700 characters | 16.279 | 0.145 | 112× |
| Cleanup case-only similarity, 700 characters | 17.198 | 0.0152 | 1,131× |
| Replay three missed finals out of 10,000 | 0.17306 | 0.00071 | 244× |
| Persist 1,000 cleanup updates | 106.635 | 2.720 | 39.2× |
| Python word error counts, 1,500 reference words | 680.881 | 3.518 | 194× |
| Python language / live / taxonomy alignments, same input | 273.203 / 333.681 / 271.189 | 3.443 / 3.439 / 3.471 | 79× / 97× / 78× |
| Character edit distance on that transcript | 2,865.939 | 18.683 | 153× |
| Diarization error rate, one hour and six speakers | 411.410 | 2.242 | 184× |
| Extended speaker metrics, same hour | 413.393 | 2.275 | 182× |

Profiling the original scoring driver recorded 52.4 million calls, including 18.2 million calls to `min`. The character distance loop alone used 5.79 seconds of 17.25 profiled seconds. The original spelling guard dominated the server benchmark. Profiling informed the algorithms. Timings above were collected without the profiler.

The Swift core driver takes five samples after warmup. Audio uses the median of three seven-sample medians. Server timings use seven samples. Scoring uses five after warmup and prints an output digest. All seven scoring digests and all core benchmark checksums matched. The waveform fix intentionally covers previously omitted tail samples. The waveform test checks each position, including that tail.

### Reproduce locally

From the repository root, use the same Python environment as the server CI job. The old code comes from Git objects, so this leaves the working tree intact.

```bash
base=$(mktemp -d)
git archive 05c27e6 app/Sources server eval | tar -xf - -C "$base"
.venv/bin/python bench/scoring.py --root "$base"
.venv/bin/python bench/scoring.py
.venv/bin/python bench/server.py --root "$base"
.venv/bin/python bench/server.py
for tree in "$base" .; do
  swiftc -O -package-name Transcriber "$tree"/app/Sources/TranscriberCore/{,Evaluation/}*.swift bench/core.swift -o "$base/core"
  "$base/core"
done
```

[Audio benchmark instructions](../bench/audio.swift) explain the equivalent optimized build and the old location of the PCM helper. The other drivers are [core](../bench/core.swift), [scoring](../bench/scoring.py) and [server](../bench/server.py).

## Size and architecture

Physical lines include blank lines and comments. The count includes all regular Swift files under the app and sidecar source roots, all Python modules under the server, and the client HTML and JavaScript. It excludes tests, benchmarks outside those roots, packages, dependencies, generated output and documents. The broader count adds the Python evaluation tools and experimental Swift sources, excluding symbolic links.

| Scope | Before | After | Net |
|---|---:|---:|---:|
| Native sources, including bundled command-line targets | 26,752 | 26,605 | −147 |
| Python server | 2,365 | 2,397 | +32 |
| Client | 414 | 502 | +88 |
| Sidecar | 256 | 256 | 0 |
| Runtime total | 29,787 | 29,760 | −27 |
| Evaluation tools | 13,679 | 13,535 | −144 |
| Experimental backend | 421 | 421 | 0 |
| Broader total | 43,887 | 43,716 | −171 |

Shared implementations now handle both permission rows, speaker overlap lookups, PCM conversion, final transcript writes, search indexing, speaker synchronization, evaluation file hashing, edit paths and diarization frame accounting. The client grew to handle admission, reconnection, partial-frame drainage and final acknowledgments. The server adds exclusive archive creation and transaction protection.

The native app, sidecar and legacy server have separate consumers. Removing a target would break existing entry points. The experimental package deliberately pins a different inference dependency. Combining those dependency graphs would change the shipping model environment. The audit kept these boundaries.

## Verification and history

[Commit inventory](AUDIT-HISTORY.csv) covers 205 unique commits across fetched branches, 189 reachable from the baseline, 16 outside it and 22 merges in total. The clone is unshallow and Git object verification passed. Inventory categories use first-parent file changes. Test-file counts describe files changed in that commit. The evidence column identifies relevant regression suites or limits, including existing tests. A suite association does not establish complete coverage of a commit. Feature work and merge commits can contain additional unclassified bugs.

| Check | Observed result |
|---|---|
| Python suite | 682 baseline, 702 final passed. One Starlette warning about the existing test client dependency. |
| Node client and worklet | 14 passed across simulated sockets, admission, reconnection, mute, tail flush and eight input rates. |
| Core / Engine XCTest | 309 / 235 passed. Two opt-in process tests skipped by the normal runner. |
| Swift Testing | 37 passed. |
| Standalone Store logic / experimental backend | 26 / 7 passed. Store coverage includes job outcomes, quit coordination, stop decisions, failed live writes and path safety. |
| Native builds | Debug builds of transcribe, diarbench, asrd and nemodiarbench succeeded. The merged permission row and both callers' construction syntax typechecked in isolation. |
| CLI integration | All 12 combinations of missing, empty or unreadable inputs and filename forms returned the expected error, preserving existing output. The bundled comparison fixture scored its two referenced items and reported the third as unavailable. |
| Historical latency results | Reanalysis of 72 + 36 saved runs reproduced both analysis JSON objects exactly. Only the creation timestamp differed in the decision. Production defaults stayed unchanged. |
| Independent checks | 2,000 additional seeded segment pairs matched both original scoring dictionaries exactly. The scalar edit oracle checks all 3,969 binary input pairs through length five under all three tie orders plus longer checkpoint cases. The CI summary gate passed 27 synthetic count combinations. |

This Mac has Apple Command Line Tools. The standard `swift test` could not import XCTest, and `swift build` could not load SwiftDataMacros. Test execution used an isolated build of swift-corelibs-xctest at `18494ea`, generated test lists including extensions, and the installed Swift Testing framework. XCTest harnesses used Swift 5 compatibility mode. The core and engine tests also typechecked in Swift 6. Store code with macro stand-ins was useful for checking signatures only. It provides no evidence about SwiftData persistence. Run the ordinary Xcode workflow before release.

### Regression properties and proof sketches

- **Commit order and ring storage.** A forced commit consumes only the longest eligible prefix. Filtering arbitrary positions and then dropping a count turned A ending at 100 and B ending at 80 into B twice at cutoff 80. Removing exactly the selected prefix preserves the suffix. Both languages exercise reordered timestamps. For a ring push of length L and discard of D, retained bytes change by L − D and discarded bytes by D. Their sum therefore advances by L regardless of chunking. Delayed snapshots and long recordings exercise compaction. Related history includes `a65c256`, `341dab2` and `bb54b83`.
- **Overlap and text.** Sorted starts and prefix maxima of ends are monotone. Before the lower bound every interval ends too early. At or after the upper bound every interval starts too late. Explicit checks on the remaining candidates therefore preserve all valid overlaps, including ties. Nested same-speaker turns keep their furthest end. Generated cases check against full scans, clipped Unicode highlights and stable lane order. Related history includes `ce011cb` and `b35ad60`.
- **Audio.** For N samples split into k buckets, write N = qk + r. After i buckets the cursor is iq + floor(ir/k), with carry ir modulo k. At i = k the cursor is N, proving exact partition coverage. Generated tests cover all 65,536 PCM codes, partial WAVs, channel selection, duration tolerances, label reuse and cache deletion. In the worklet, each sample adds 16,000 phase units and each emitted sample subtracts the input rate. The remainder stays within one rate, proving the count floor(N × 16,000 / rate). Related history includes `23fdbb4`, `acd1bc5` and `61e8205`.
- **Edits and speaker assignments.** In unit-cost edit distance adjacent cell differences are −1, 0 or +1. The bit-vector implementation stores the two nonzero cases. For an unequal pair, a substitution is optimal exactly when the current cost exceeds the diagonal by one. The same test applies to the upper and left neighbours for deletion and insertion. The backtrace follows each caller's existing priority. Checkpoints store exact row differences, so replaying a block regenerates the same moves. For speaker metrics, active speaker sets are constant between sorted edges. Multiplying each contribution by the run length gives the same sum as visiting every frame. The assignment cost reserves lower digits for deterministic tie order, bounded below one frame of primary weight. Exhaustive small matrices validate both historical rules. Related history includes `d172b04`, `4b6d86c` and `6c0c9b5`.
- **Data and provenance.** Exclusive file creation protects orphan WAVs, cleanup updates share a transaction, and a reaper rechecks ownership after yielding. The writer rejects completed or unrelated partial revisions. File removal follows a successful metadata save. Generated tests cover job failures, revision selection, reusing a merged label, and invalid file paths. The SwiftData-dependent cases remain unexecuted. The latency harness checks the plan fingerprint before accepting cached runs, scoring, promotion and comparison. Older plans have only the reference span digest. New plans also cover reference text. Related history includes `19b2f4d`, `ea0705c`, `2753fd9`, `e9f8cba` and `cab57f7`.

These are local mathematical arguments and executable checks. The audit does not establish a machine-checked proof of every invariant, or a property test for every defect in the history.

## Remaining risks

1. Full SwiftData integration, UI workflows, signed release assembly, microphone permissions, real device changes, model downloads and end-to-end recognition accuracy and latency remain unverified.
2. The standard process-kill tests require Xcode's test launcher. A separate probe ran their actual synthetic writer child and inspected interrupted files with afinfo. With the one-second initial fragment, a kill at 0.8 seconds left no readable file. At 2.3, 4.0 and 5.5 seconds it reported about 1.04 seconds of recoverable audio. A crash can lose the open fragment. Interrupted cleanup after metadata deletion can leave orphan files.
3. The browser queues 30 seconds while disconnected. Longer outages can lose buffered audio. The legacy server flushes already decoded hypotheses on stop. Audio shorter than the last decode interval may be archived without corresponding text. A stopped session ID now returns `session_exists` to prevent overwriting an existing recording. Clients should generate a fresh ID for a new recording.
4. Deeply nested spans may still force quadratic scans. Search still considers at most 400 candidate recordings. The exact speaker assignment uses arbitrary-precision weights and a dense matrix. Large, fragmented label sets can consume substantial memory.
5. The local results exclude remote CI. The legacy server's existing deployment trust boundary still applies. No production recordings, account credentials or private references were used.
