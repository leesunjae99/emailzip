## Context

Greenfield iOS app. The author's workflow: iPhone with iCloud Photos (Optimize Storage) to a Windows PC with no AirDrop and no Apple software. Failures observed with Apple Photos: export stalls on "Preparing..." during iCloud original downloads, no per-item retry, and HEIC/HEVC output that Windows cannot open without extra codecs.

Constraints:
- No backend. Everything on-device (privacy, zero hosting cost, simpler App Review, free app).
- iOS suspends apps in the background; a long export must either stay foregrounded or use an approved long-running mechanism.
- Photos/videos can be tens of GB; memory must stay bounded and disk space is finite.
- System encoders only (no licensed third-party codecs).

## Goals / Non-Goals

**Goals:**
- Reliable bulk export where a single stalled item never blocks the batch.
- Output that opens on a stock Windows PC (JPG/PNG, H.264 MP4, standard zip).
- Simple PC delivery with no software installed on the PC.
- Resumable jobs; flat memory use for very large exports.
- Pass App Store review as a free app that collects no data.

**Non-Goals:**
- Cloud relay, hosted links, accounts, analytics.
- A Windows companion app.
- Editing or organizing photos.

## Decisions

### D1: Native Swift + SwiftUI (not Flutter / React Native)
The core work is PhotoKit, AVFoundation, ImageIO, Network.framework and background tasks. Cross-platform frameworks would wrap all of it through plugins, adding bugs and delaying new-iOS-API access (e.g. `BGContinuedProcessingTask`). UI is simple (3-4 screens) so SwiftUI is enough.
Alternatives: Flutter/React Native (rejected: plugin layer over every key API, no benefit since iOS-only); UIKit (rejected: more code for no gain). Minimum iOS 17 for modern SwiftUI/Observation; iOS 26 features are used opportunistically.

### D2: Primary PC delivery = on-device local web server
The phone starts an HTTP server (Network.framework `NWListener`) on the Wi-Fi network and shows a URL plus QR code. On the PC the user opens the URL in any browser and downloads the zip parts (HTTP Range supported so downloads can resume). Advertised via Bonjour (`<device>.local`) with the raw IP URL always shown as fallback, because mDNS on Windows is not guaranteed.
Why: PC has no AirDrop; USB needs iTunes/Apple drivers; cloud relay contradicts the no-backend/privacy stance.
Alternatives: Share sheet to Files/cloud drive (kept as secondary; works but depends on third-party apps); email (secondary; attachment limits make it only suitable for small exports); WebDAV/SMB (rejected: Windows setup friction); USB file sharing via `UIFileSharingEnabled` + iTunes (rejected: needs Apple software).
Constraints: server runs only while the app is foregrounded and screen is kept awake (`isIdleTimerDisabled`); plain HTTP on the LAN with a random one-time access token in the URL to prevent other LAN devices fetching files; server binds only while a transfer screen is open.
Spike result (1.5, 1.6): the server works on a Personal Team, and a Windows PC downloaded a 200 MB file and the converted MP4 over Wi-Fi by IP address. The decision stands. Still unproven: `.local` on Windows, Range/resume, and multi-GB transfers (the 4 GB question). Keep the IP/QR URL as the primary path and treat parts as the unit of download.

### D3: Per-asset job pipeline with watchdog
Each asset is a job: `fetch -> convert -> zip-append -> cleanup`. A coordinator actor runs jobs with bounded concurrency (default 3 fetches, 1 conversion at a time to limit CPU/thermal load, 1 zip writer). Fetch uses `PHAssetResourceManager.requestData(for:options:dataReceivedHandler:completionHandler:)` (not `writeData`, because only `requestData` returns the request ID that `cancelDataRequest` needs for the watchdog) with `isNetworkAccessAllowed = true` and a progress handler, appending chunks to a file. A watchdog cancels and retries any fetch with no progress for 60 s; after 3 attempts the job is marked `failed` and the batch continues. Users can retry failed items at the end.
Why: this is the exact failure mode of Apple Photos. Writing resources to files (not into memory) keeps memory flat.
Alternatives: `PHImageManager.requestImage` (rejected: returns decoded, possibly degraded images and gives less control over originals); serial processing (rejected: slow).

### D4: Format conversion with system frameworks
- Photos: ImageIO (`CGImageSource` -> `CGImageDestination`) HEIC to JPEG (quality 0.9 default) or PNG; convert Display P3 to sRGB for PC compatibility; preserve EXIF/GPS (toggle to strip location); apply orientation. Non-HEIC JPEG/PNG sources pass through untouched.
- Videos: if already H.264/AAC in MOV/MP4, remux to `.mp4` via passthrough; otherwise transcode HEVC to H.264 with `AVAssetExportSession` (or `AVAssetWriter` if presets cannot force H.264), reporting progress. HDR/Dolby Vision is tone-mapped to SDR by default.
  Spike result (1.6): `AVAssetExportSession` with the 1920x1080 preset turned a 1080p60 HEVC HLG clip into H.264 High / SDR BT.709 / AAC `.mp4`, and it played on Windows (user-reported). So `AVAssetWriter` is not needed for this case and stays a fallback only. Because that preset downscales 4K, production must choose a preset from the source resolution (or use the highest-quality preset). 4K, Dolby Vision, high-bitrate and long clips are untested.
- Live Photos: still only by default; optional paired video as MP4.
- RAW/ProRAW: exported as original DNG by default (no conversion).
- Setting "Keep originals (HEIC/HEVC)" skips conversion for users with codecs installed.
Why: avoids licensed third-party encoders (review/licensing risk) and uses hardware encoders for speed and battery.

### D5: Streaming zip writer, store mode, Zip64, independent parts
In-house writer (~250 lines) using local file headers whose CRC is patched after the file is streamed (seekable output, so no data descriptors), streaming appends, CRC32 in pure Swift (slice-by-8), Zip64 extra fields when needed. Method = store (no deflate): HEIC-converted JPEG and H.264 are already compressed so deflate only burns CPU and battery. Output is split into independent zip files (default target 2 GB each, user adjustable) rather than a spanned archive, so Windows Explorer opens each part normally and a failure loses at most one part.
Alternatives: ZIPFoundation or similar package (acceptable fallback if the in-house writer takes too long; lacks guaranteed streaming data-descriptor mode); deflate (rejected, no size benefit); single giant zip (rejected: fragile for download and Windows 4 GB legacy tools).
File names: unique, sortable, no illegal Windows characters (`IMG_1234.JPG`, dedup with suffix, preserve capture date in zip entry timestamp).

### D6: Persistence and resume
Export job state (selection, settings, per-asset status, part list) is persisted as an atomically written Codable JSON manifest in Application Support after each state change. On launch, an unfinished job offers Resume. Completed parts on disk are kept; incomplete parts are discarded and rebuilt from the last fully appended asset boundary (simplest: each part is only finalized after all its assets are appended; an interrupted part is rebuilt).
Alternatives: SwiftData/Core Data (rejected: heavier than needed for one active job); no persistence (rejected: resume is a core promise).

### D7: Long-running execution
- iOS 26+: `BGContinuedProcessingTask` to continue the export when the user leaves the app, with system progress UI.
- iOS 17-25 (and during the web server transfer): keep the app foregrounded with the idle timer disabled and show a clear "keep this screen open" message. If backgrounded, jobs pause and resume on return.
- Also use `UIApplication.beginBackgroundTask` to finish the current asset and flush the manifest safely when backgrounded.
This is the biggest technical risk; validate it in the first spike.
Spike result (1.4): the iOS 26+ path works. A 120 s `BGContinuedProcessingTask` job kept running after Home was pressed (maxGap 1.1 s, launch handler ran, completed). The same job as a plain loop was suspended for 62.6 s. Implementation rule learned: the launch and expiration handlers are called on a background queue, so under Swift 6 they must be built in `nonisolated` code and must not be closures inherited from a `@MainActor` type (the first attempt crashed that way). Still unproven: runs longer than 120 s, screen lock, the `beginBackgroundTask` mode, user cancel from the system UI, and the iOS 17-25 foreground fallback behavior.

### D8: Storage management
Before starting, estimate output size (sum of resource sizes, with a 1.5x worst-case factor for video transcoding) and compare with free space (`volumeAvailableCapacityForImportantUsage`). Intermediate files are deleted as soon as they are appended. Finished parts live in Application Support (excluded from iCloud backup via `isExcludedFromBackup`) and are deleted after delivery confirmation or manually.

### D9: App structure
Single app target, modules by folder: `Selection`, `ExportEngine` (coordinator, fetcher, converter), `Zip`, `Delivery` (server, share sheet), `Persistence`, `UI`. Swift concurrency (actors, `AsyncStream` for progress), Observation framework for UI state. Engine has no UI dependencies so it can be unit-tested; PhotoKit access is behind protocols so tests use fakes.

### D10: Two-phase distribution (personal first, App Store later)
**Phase 1 - personal use:** build with Xcode and a free Apple ID "Personal Team", install on the author's iPhone (Developer Mode on). Constraints accepted: the build expires after 7 days (re-run from Xcode weekly; AltStore/SideStore can automate refresh as an optional convenience), at most 3 sideloaded apps per device, and a limited set of capabilities. Everything the app needs by default (PhotoKit, AVFoundation, ImageIO, Network.framework server, Bonjour, local network permission, idle-timer control, `beginBackgroundTask`) is expected to work on a Personal Team. Anything needing a paid-only capability must be optional, or must degrade gracefully, so the Phase 1 app still works fully.

**Capability uncertainty (resolved by spike 1.4):** `BGContinuedProcessingTask` signs and runs on a Personal Team (only the `BGTaskSchedulerPermittedIdentifiers` Info.plist entry was needed). Phase 1 can therefore use the background path on iOS 26+ without a build flag. The foreground keep-awake path (D7) is still required for iOS 17-25.

**Phase 2 prerequisites kept in mind from day one:** system codecs only, no private APIs, no third-party SDKs, no network calls except the user-initiated local transfer, persisted data kept in the app sandbox, clear permission strings, and a bundle id and display name that avoid Apple trademarks. Phase 2 adds paid membership, privacy manifest, privacy policy, App Store metadata, TestFlight and submission.

**App Store posture (Phase 2):** Free, no ads/IAP/accounts/analytics. Privacy manifest (`PrivacyInfo.xcprivacy`) declaring no tracking and required-reason APIs actually used (file timestamp, disk space, user defaults). Privacy label: Data Not Collected. Hosted privacy policy page (static, e.g. GitHub Pages). Local Network permission string explains the PC download page. App name avoids "Photos"/"iCloud"/Apple marks. Review notes explain the local server and provide a way to test without a PC (share sheet path). Distribute via TestFlight first.

## Risks / Trade-offs

- [Export dies when app is backgrounded] -> `BGContinuedProcessingTask` on iOS 26+, foreground keep-awake on older, pause/resume and a spike task up front.
- [iCloud downloads still stall or are slow] -> per-item watchdog, retry, skip, retry-failed pass; set expectations in UI (network-bound); allow Wi-Fi-only guidance.
- [Phone and PC on different networks, client isolation on guest/hotel Wi-Fi] -> show clear diagnostics; fall back to share sheet/Save to Files; document hotspot trick (phone Personal Hotspot with PC joined).
- [mDNS `.local` not resolving on Windows] -> always show IP URL and QR code.
- [LAN exposure of private photos] -> one-time random token, server only while transfer screen open, shut down on completion/cancel, HTTP bound to current Wi-Fi interface only.
- [Disk full mid-export] -> up-front estimate, per-asset cleanup, graceful pause with message.
- [Thermal throttling / battery drain during video transcoding] -> limit conversion concurrency, show thermal state warning, pause when `ProcessInfo.thermalState` is serious.
- [HDR / Live Photo / edited-asset edge cases] -> default to rendered edited version with toggle for originals; explicit tests with sample library; document known limits.
- [App Review rejection on local network or "minimal functionality"] -> clear purpose strings, review notes, polished UX, real utility beyond share sheet.
- [Free Personal Team build expires every 7 days] -> re-install from Xcode weekly (or AltStore/SideStore); export manifests live in the app container, so an in-progress export can resume after reinstall only if the app is updated in place rather than deleted. Warn users not to delete the app mid-export.
- [A needed capability is unavailable on a free Personal Team] -> verify in the first spike; keep paid-only capabilities optional behind build flags.
- [Apple Developer Program fee for a free app (Phase 2)] -> accepted cost (USD 99/year), deferred until the app works well for personal use.

## Migration Plan

Greenfield; nothing to migrate. Rollout: Phase 1 personal device builds via Xcode with a free Personal Team -> (once satisfied) Phase 2: join the Developer Program, TestFlight (internal, then external), App Store submission. Rollback is re-installing a previous build, or in Phase 2 releasing a new build or pulling the app from sale.

## Spike Findings (iPhone 17 Pro, iOS 27.2, free Personal Team, 2026-12-04)

Method: spike screens in the app write to `Documents/spike-log.txt`; the log and output files were pulled with `devicectl` and inspected on the Mac.

**Confirmed**
- **iCloud fetch (1.2):** `requestData` with `isNetworkAccessAllowed` works on a Personal Team. A 17.5 MB video that was not on the device downloaded in 6.8 s (about 2.6 MB/s) with progress callbacks firing. An 861 KB HEIC took 0.9 s. Single items only.
- **Backgrounding (1.4):** a plain job was suspended once the app went to the background; its 1 s heartbeat stopped for 62.6 s and resumed on return. A `BGContinuedProcessingTask` job of 120 s, started and then sent to the background with Home, ran to completion with maxGap 1.1 s and no expiration, on a Personal Team. The first attempt crashed because the handlers were main-actor-isolated under Swift 6; fixed with `nonisolated` handlers. Source of this result: the user read the log on the phone; the log was not saved in the repo.
- **Concurrent fetch (1.3):** the user ran 50 iCloud-only items at concurrency 3 and reported that all completed with no `FAIL` lines. Source: user report only, not a saved log.
- **Video (1.6):** a 1080p60 HEVC HLG (HDR) clip exported with the 1920x1080 preset as `.mp4` came out as H.264 High@4.2, yuv420p, BT.709 (SDR), AAC. The 7.4 s clip took 1.8 s; 22 MB became 17.8 MB. Verified with ffprobe and ffmpeg on the Mac (decodes). So `AVAssetExportSession` tone-mapped HLG to SDR and produced H.264 without needing `AVAssetWriter`, for this case. The output has `moov` after `mdat` (no fast-start) and several timed-metadata tracks; both are harmless for local playback. The file was pulled over the Wi-Fi page and the user reported it plays on Windows.
- **Server (1.5):** after adding listener restart and a visible failure state, the server stayed up and a Windows PC on the same Wi-Fi (192.168.86.41) loaded the index page and requested the 200 MB file by IP address; the user reported the download worked. The first run's `-65569 DefunctConnection` did not recur (cause unknown; it may have been the screen locking or the local network prompt, and was not reproduced).

**Not proven**
- **1.3 thin evidence:** 50/50 completed, but only as a user report. Not recorded: photos vs videos, the `STALL` count (so whether the watchdog ever fired), total bytes, wall time and throughput, and any comparison against Apple Photos. The central hypothesis (a watchdog-and-retry queue is more reliable than Photos) is therefore supported but not measured. A rerun with the `SUMMARY` line saved would fix this.
- **1.4 gaps:** only 120 s with Home was run (the task called for 10 minutes). Not tested: longer runs with real I/O and iCloud downloads, screen lock, the `beginBackgroundTask` mode, cancel from the system UI, and iOS 17-25.
- **1.5 gaps:** the Host header is not logged, so it is unknown whether the `.local` name worked on Windows. No `Range` request has been seen, so resume is untested against a real client. The download hash comparison is user-reported, not logged. Only 200 MB was tried; real exports are around 4 GB.
- **1.6 gaps:** Windows playback is user-reported (player and color/sync checks not recorded). Only a short 1080p clip was tried; the 1920x1080 preset would downscale 4K, and the highest-quality and passthrough presets were not tried.

**Design implications**
- The server must watch listener state, then restart it or show a failure. It must never keep displaying a dead URL. (Implemented in the spike: up to 5 restarts, then a red error.)
- The server only runs while the transfer screen is open and the phone is unlocked, so the UI must say so clearly.
- The spike used undocumented KVC keys (`locallyAvailable`, `fileSize`) on `PHAssetResource` to find iCloud-only items and sizes. That is fine for a spike, but production code, especially for the App Store, needs a public approach for "is this on the device" and for size estimates. Candidates: attempt a fetch with network access off and inspect the error, or estimate from duration and pixel dimensions.


## Open Questions

- Stream the zip directly to the browser (no staged parts on disk, saves space, but no resume) versus staging parts first (current decision)? Revisit after the storage spike.
- Can `AVAssetExportSession` reliably force H.264 for all HEVC/HDR inputs, or is `AVAssetWriter` needed? Partially answered: yes for a 1080p60 HLG clip, and it plays on Windows (spike 1.6). 4K, Dolby Vision, high-bitrate and long clips are untested, and the 1920x1080 preset would downscale 4K.
- Do we want PNG at all given file size (current: optional, off by default)?
- Final app name and bundle id (must avoid Apple trademarks). A Personal Team bundle id may need to change to a final one for Phase 2, which installs as a new app; no data migration is needed.
- Does a free Personal Team allow the background modes / `BGContinuedProcessingTask` needed by D7? Answered by spike 1.4: yes, it signs and runs. Still open: long runs, screen lock, and the `beginBackgroundTask` mode.
- Minimum iOS: 17 chosen for SwiftUI Observation; reconsider if wider device support is wanted.
