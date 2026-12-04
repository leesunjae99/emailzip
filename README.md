# EmailZip

A native iOS app that exports photos and videos from the Apple Photos library into PC-friendly files (JPG/PNG, H.264 MP4) packed into zip archives, and hands them to a Windows PC over the local Wi-Fi network. It works reliably even when the originals live in iCloud. There is no backend, no account, no analytics and no ads.

> **Status:** Phase 1 (personal use, sideloaded with a free Apple "Personal Team") is functionally complete. Phase 2 (App Store release) has not started. See [Status and known gaps](#status-and-known-gaps) for what has and has not been verified on a device.

## The problem

Moving a large photo library from an iPhone to a Windows PC is painful:

- Apple Photos export stalls on "Preparing..." while downloading iCloud originals, with no per-item retry and no way to skip a stuck item.
- Exports are HEIC/HEVC, which stock Windows can't open without extra codecs.
- AirDrop doesn't exist on Windows, and USB transfer needs Apple software.

## What the app does

1. **Select** photos and videos by album, date range or manual pick. It shows an estimated output size and checks free space first. Limited photo access is supported.
2. **Export** each asset as an independent job (fetch, convert, zip, cleanup) with limited concurrency, per-item progress, automatic retry and skip-on-stall. One stuck iCloud item never blocks the batch.
3. **Convert** for PC compatibility: HEIC to JPG (or PNG), HEVC/HDR video to H.264/SDR MP4, Live Photos to a still (optionally plus video). RAW/DNG is passed through, and there is a "Keep originals" option.
4. **Package** into streamed, store-mode zips with Zip64, split into independent parts (default 2 GB).
5. **Deliver** through a temporary web page served by the phone on the local network (URL plus QR code). Any browser on the PC can download it, with no software to install. Share sheet, Save to Files and Mail are secondary paths.
6. **Resume** after relaunch or interruption.

## Tech stack

| Area | Choice |
|---|---|
| Language / UI | Swift 6 (strict concurrency), SwiftUI, Observation framework |
| Min. OS | iOS 17 (iOS 26 features used opportunistically) |
| Photo access | PhotoKit (`PHAsset`, `PHAssetResourceManager.requestData`) |
| Image conversion | ImageIO (`CGImageSource` / `CGImageDestination`) |
| Video conversion | AVFoundation (`AVAssetExportSession`) |
| Zip | In-house streaming writer (store mode, Zip64, pure-Swift CRC32) |
| Local transfer server | Network.framework (`NWListener`), hand-written HTTP/1.1 with Range support, Bonjour (`_http._tcp`) |
| Background execution | `BGContinuedProcessingTask` (iOS 26+), foreground keep-awake fallback, `beginBackgroundTask` |
| Concurrency | Actors, `AsyncStream`, `TaskGroup`, an `AsyncLimiter` actor |
| Persistence | Atomically written Codable JSON manifest (no Core Data / SwiftData) |
| Build / project | Swift Package (`ExportCore`), XcodeGen (`project.yml`), Xcode |
| Testing | Swift Testing, 141 tests in 23 suites |
| Process | [OpenSpec](https://github.com/Fission-AI/OpenSpec) spec-driven changes under `openspec/` |
| Third-party dependencies | None. System frameworks only. |

## Architecture

```mermaid
flowchart LR
    UI[SwiftUI App target<br/>Selection, Options, Progress, Delivery] --> Core
    subgraph Core[ExportCore Swift package - no UI dependencies]
        Sel[Selection<br/>estimate, storage check] --> Coord
        Coord[ExportCoordinator actor] --> Fetch[ResourceFetcher<br/>watchdog + retry]
        Coord --> Conv[ImageConverter / VideoConverter]
        Coord --> Zip[ZipWriter / SplitZipWriter]
        Coord --> Store[ExportStorage<br/>JSON manifest]
        Srv[DeliveryServer<br/>NWListener HTTP]
    end
    Fetch --> PK[(PhotoKit / iCloud)]
    Zip --> Disk[(App sandbox)]
    Srv --> Disk
    Srv -->|Wi-Fi, token URL| PC[Windows browser]
```

- **`ExportCore`** (`Packages/ExportCore`) is a UI-free library holding all the logic. PhotoKit is hidden behind protocols (`PhotoLibraryProtocols.swift`), so the pipeline is tested with fakes and no device.
- **`App/`** is a thin SwiftUI layer: selection, options, progress, delivery, exports list.
- `project.yml` is the source of truth for the Xcode project. The generated `.xcodeproj` is git-ignored.

## Design decisions worth discussing

Full rationale and rejected alternatives are in [`openspec/changes/photo-export-app/design.md`](openspec/changes/photo-export-app/design.md).

- **Native Swift, not Flutter/React Native.** Every important API (PhotoKit, AVFoundation, ImageIO, Network.framework, BackgroundTasks) is iOS-only, so a cross-platform layer would only add plugin wrappers.
- **Local web server instead of a cloud relay.** A cloud relay would need a backend and would contradict the privacy stance. The phone shows a URL and QR code. The raw IP is always shown because `.local` (mDNS) isn't guaranteed on Windows.
- **Per-asset jobs with a stall watchdog.** This targets Apple Photos' actual failure mode. Fetch uses `requestData`, not `writeData`, because only `requestData` returns the request ID needed to cancel a stalled request. Chunks stream to disk, so memory stays flat. A fetch with no progress for 60 s is cancelled and retried (3 attempts, backoff 2 s then 8 s) and then marked failed so the batch continues. Concurrency is 3 downloads, 1 conversion and 1 zip writer.
- **Custom streaming zip writer.** Entries use store mode because JPEG and H.264 are already compressed, so deflate would only burn battery. Local headers are written first and the CRC is patched afterwards, which works because the output is seekable. Zip64 is used for large entries, and output is split into independent zip files rather than a spanned archive, so Windows Explorer opens each part and a failure loses at most one part. A real >4 GB entry is verified with `unzip -t` (opt-in test).
- **Crash-safe resume.** Job state is an atomically written JSON manifest. Finalized parts are kept and an interrupted part is rebuilt from the last asset boundary.
- **System codecs only.** No licensed encoders, which keeps App Review and licensing simple and uses hardware encoders.
- **Thermal and battery awareness.** At serious thermal state the app drops to 1 download and 1 conversion, and at critical it holds. It warns on low battery for large jobs.

## Security and privacy hardening

A self-review of the shipped code found a real privacy bug and several weaknesses in the Wi-Fi server. Each was written up with a severity, a decision and a test in [`openspec/changes/harden-privacy-and-delivery`](openspec/changes/harden-privacy-and-delivery/design.md) (findings F1 to F12).

| Finding | Fix |
|---|---|
| **Bug:** "Include location = off" still leaked GPS for Keep-original photos, RAW/DNG and all videos | Photos are rewritten with `CGImageDestinationAddImageFromSource` and a null GPS dictionary. Videos use `AVAssetExportSession` with `metadataItemFilter = .forSharing()` in passthrough mode, then the output is read back and rejected if any location item remains. If location can't be removed (for example DNG with GPS), the asset **fails closed** instead of leaking. |
| 40-bit access token | 16 characters (about 79 bits) from a readable alphabet |
| No abuse limits | 16-connection cap, 10 s request timeout, 30 s send-stall timeout, per-host throttle (10 wrong tokens in 60 s gives HTTP 429) with a bounded table |
| Reachable beyond the LAN in hotspot mode | Peer-address allow-list (RFC1918, link-local, loopback, IPv6 ULA, IPv4-mapped unwrap) and cellular interface prohibited |
| Response headers | Sanitized `Content-Disposition` filename, `Cache-Control: no-store`, `nosniff`, `Referrer-Policy`, CSP on the index |
| Plain HTTP | Deliberate: see trade-offs below. The UI warns the user instead. |
| Full-quality unencrypted exports stay on the phone | Offer (never force) deletion once every part has been sent. Explicit file protection class. |
| Inaccurate "nothing leaves your device" text | Reworded to say originals may be downloaded from iCloud and that EmailZip itself uploads nothing |

### Deliberate trade-offs

- **No HTTPS.** A self-signed cert gives a full-page browser warning on every PC and trains users to click through. The app is honest about it instead: the page is HTTP, the token is high-entropy and short-lived, and the server only runs while the transfer screen is open.
- **No zip encryption.** Windows Explorer can't open AES zips.
- **No auto-delete.** "Sent" means the phone finished sending, not that the PC saved the file. Automatic deletion could destroy the only copy.
- **Fail closed over silent leak.** Some ProRAW users with location off will see failures. That is intended.

## Spikes and evidence

Risky unknowns were spiked on a physical iPhone before building (iCloud fetch, background execution, the HTTP server, HDR to H.264). The results are in the "Spike Findings" section of [`design.md`](openspec/changes/photo-export-app/design.md). Examples:

- A plain job was suspended for 62.6 s in the background. A `BGContinuedProcessingTask` ran to completion and signs and runs on a free Personal Team.
- The first continued-task attempt crashed because its handlers inherited `@MainActor` isolation under Swift 6 but are invoked on a background queue. The fix was to build them in `nonisolated` code.
- `AVAssetExportSession` alone tone-mapped a 1080p60 HLG HEVC clip to SDR H.264, so `AVAssetWriter` wasn't needed.
- Spike for location removal: `CopyImageSource` with `kCGImageMetadataShouldExcludeGPS` does **not** remove GPS from PNG/HEIC, which ruled out the "lossless" approach before any code was written.

## Running it

Prerequisites: Xcode (iOS 17+ SDK), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
./run-tests.sh          # xcodegen generate, ExportCore tests, simulator build
```

Or step by step:

```bash
xcodegen generate
cd Packages/ExportCore && swift test
# opt-in: real >4 GB zip entry test
EXPORTCORE_BIG=1 swift test --filter bigEntryOver4GBIsValid
```

To run on a device, open `EmailZip.xcodeproj`, set your own `DEVELOPMENT_TEAM` in `project.yml` (a free Personal Team works) and change the bundle id. The simulator can't reproduce iCloud downloads or background behavior, so those need a physical iPhone with iCloud Photos "Optimize Storage" on. Personal Team builds expire after 7 days.

## Repository layout

```
App/                    SwiftUI app (UI, Delivery, Export session glue)
Packages/ExportCore/    All logic: Selection, ExportEngine, Zip, Delivery, Persistence + tests
openspec/changes/       Specs, designs and task lists (photo-export-app, harden-privacy-and-delivery)
project.yml             XcodeGen project definition
run-tests.sh            Local test and build script
```

## Status and known gaps

Test status: `swift test` passes (141 tests, 23 suites). The tests cover the coordinator with fake fetchers (stall, retry, failure isolation, resume), the zip writer, conversion and location stripping, and the delivery server over loopback with `URLSession`.

Not yet verified. These are tracked as open tasks in the OpenSpec files:

- Peak memory while writing a multi-GB archive (task 4.7), and opening zips in Windows Explorer and 7-Zip (4.8).
- An end-to-end 5 GB download on Windows Chrome/Edge with hash checks (7.8). The server has only been tried with a 200 MB file. `.local` name resolution and HTTP Range resume against a real client are untested.
- A real-device pass on the UI and the continued-task path. Most UI was built and compiled but not exercised on a device. There are no automated UI tests, and no VoiceOver, Dynamic Type or dark-mode pass has been done (8.3).
- The 50-item concurrent iCloud fetch result is user-reported, not a saved log, so the claim that the watchdog queue beats Apple Photos is supported but not measured.
- Manual device checks for location stripping on real geotagged files, and for the delivery server over Personal Hotspot (harden task 7.4).
- Longer background runs (the continued task was only tested for 120 s), screen lock, and the iOS 17-25 foreground fallback.
- `SelectionEstimator` uses undocumented KVC keys (`locallyAvailable`, `fileSize`) on `PHAssetResource` to detect iCloud-only items and sizes. This is acceptable for personal use but **must be replaced with a public approach before App Store submission**.
- The 1920x1080 export preset would downscale 4K video, and the preset needs to be chosen from source resolution. 4K, Dolby Vision and long clips are untested.

Phase 2 (App Store) is not started: privacy manifest, trademark-safe name and bundle id, privacy policy, TestFlight and review notes.

## Interview talking points

**What was the hardest problem?**
Reliability under iOS's execution model. The app has to run for minutes to hours, but iOS suspends backgrounded apps. I spiked it first on a device and found plain tasks freeze while `BGContinuedProcessingTask` keeps running. I also hit a Swift 6 isolation crash there, because system-invoked handlers can't inherit `@MainActor`.

**How did you handle large files and memory?**
Everything streams: iCloud data goes to disk in chunks, conversion is file to file, and zip entries are appended through a streaming writer. Zip64 and part-splitting handle multi-GB output. Bounded concurrency (3 / 1 / 1) limits CPU, thermals and disk. One honest gap: I haven't yet measured peak memory on a multi-GB run (task 4.7).

**Why write your own zip writer?**
I needed streaming appends and independent parts with store mode and Zip64. It's about 250 lines and is validated against `unzip -t`, including a real >4 GB entry. ZIPFoundation was the documented fallback if it had taken too long.

**How do you make a flaky network dependency reliable?**
Treat each asset as an independent job with a progress-based watchdog (not a total timeout), bounded retries with backoff, failure isolation and a retry-failed pass. Progress is persisted so the job can resume.

**What did you do about security?**
I reviewed my own shipped code and recorded 12 findings with severities. I fixed the real bug (GPS leaking despite the toggle) with an approach chosen by spiking alternatives. I hardened the server with token entropy, connection caps, timeouts, throttling, a local-peer allow-list and response headers. Then I wrote down what I chose not to fix and why (HTTPS, zip encryption, auto-delete).

**Why plain HTTP?**
The alternatives are worse for the user. A self-signed cert causes browser warnings that teach click-through behavior, and a trusted cert isn't possible for a private IP. So the mitigation is a clear warning, a 79-bit token and a short-lived server.

**How do you test code that depends on PhotoKit and the network?**
PhotoKit sits behind protocols with fakes. The HTTP server is tested end to end over loopback with `URLSession`, with `ServerLimits` shrunk so timeout and throttle tests run in about a second. What can't be simulated (iCloud, background execution, real Windows clients) is a documented manual checklist.

**Why spec-driven development (OpenSpec)?**
It forced requirements with testable scenarios, risk-first task ordering and a written record of rejected alternatives. The hardening change shows the loop: finding, design decision, spec, task, test.

**What would you do next?**
Close the measured-evidence gaps (5 GB end-to-end on Windows, memory profile, a saved log of the 50-item run), replace the KVC keys with public APIs, add UI tests and an accessibility pass, then do the Phase 2 App Store work.

**What's your honest assessment of the project's maturity?**
The core engine is well tested and its design decisions are documented. Device-level behavior is only partly proven, which is why the gaps are listed above rather than hidden.

## License

No license has been chosen yet.
