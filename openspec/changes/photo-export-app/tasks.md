> **Phase 1 (sections 1-9): personal use**, built and installed with a free Apple ID Personal Team.
> **Phase 2 (section 10): App Store release**, only after Phase 1 works well. Requires the paid Developer Program.

## 1. Risk Spikes (Phase 1; do first, on a physical iPhone)

- [x] 1.0 Install Xcode, sign in with a free Apple ID (Personal Team), enable Developer Mode on the iPhone, and run a hello-world build on the device
- [x] 1.1 Create Xcode project (SwiftUI, iOS 17+, Swift 6, generated from `project.yml` via `xcodegen generate`) with a placeholder bundle id (may change for Phase 2); app icon still to do
- [x] 1.2 Spike: fetch one iCloud-only asset via `PHAssetResourceManager.requestData` with `isNetworkAccessAllowed`, log progress and time (done: 17.5 MB video in 6.8 s; see design.md Spike Findings)
- [x] 1.3 Spike: fetch 50 iCloud-only assets with concurrency 3 and compare reliability/speed against Photos export (done: all 50 completed, no FAIL lines; user-reported, log not saved in the repo; NOT recorded: photos vs videos, STALL count, avg throughput, comparison against Photos export)
- [x] 1.4 Spike: run a dummy export, background the app, and record behavior with `beginBackgroundTask` and `BGContinuedProcessingTask` (iOS 26); record whether each signs and runs on a free Personal Team (done: baseline suspended for 62.6 s in background; Continued task ran 120 s after Home with maxGap=1.1 s, launch handler ran, completed, signs and runs on a Personal Team; first attempt crashed from main-actor-isolated handlers under Swift 6, fixed with nonisolated handlers; NOT verified: runs longer than 120 s, screen lock, `beginBackgroundTask` mode, iOS 17-25 fallback, user cancel from system UI)
- [x] 1.5 Spike: `NWListener` HTTP server reachable from a Windows browser via IP and `.local` name; verify Range requests (verified: a Windows PC loaded the index and requested the 200 MB file by IP, user reported the download worked; NOT yet verified: `.local` name on Windows, Range/resume, multi-GB transfer, hash match is user-reported not logged)
- [x] 1.6 Spike: transcode a HEVC HDR clip to H.264 MP4 with `AVAssetExportSession` and confirm playback on Windows; decide on `AVAssetWriter` if needed (done: HEVC HLG HDR 1080p60 to H.264 High/SDR BT.709/AAC in 1.8 s, 17.8 MB; plays on Windows per user; `AVAssetExportSession` is sufficient, no `AVAssetWriter` needed for this clip)
- [x] 1.7 Record spike findings in design.md Open Questions and update decisions D2, D4, D7, D10 accordingly (done 2026-12-04; 1.3 evidence is user-reported only, see design.md Spike Findings)

## 2. Project Structure and Core Models

- [x] 2.1 Create folders/modules: Selection, ExportEngine, Zip, Delivery, Persistence, UI
- [x] 2.2 Define `ExportOptions`, `ExportJob`, `AssetJob`, `AssetState` Codable models
- [x] 2.3 Define protocols for photo library access and asset resources, with fakes for tests
- [x] 2.4 Set up Swift Testing target and a CI-less local test run script

## 3. Permissions and Asset Selection (asset-selection)

- [x] 3.1 Implement photo library authorization flow with all states, including limited access and Settings link (`LibraryAccess`, `App/UI/SelectionRootView.swift`; builds, NOT yet run on a device: verify the limited picker and the denied/Settings path by hand)
- [x] 3.2 Build album list and asset grid with thumbnails (lazy loading) (`AlbumListView`, `AssetGridView`; builds, NOT yet run on a device)
- [x] 3.3 Implement multi-select, select-all, and media type filter
- [x] 3.4 Implement date range selection
- [x] 3.5 Compute selection count, estimated size, and iCloud-only count (`SelectionEstimator`; still uses the undocumented KVC keys from the spike, see design.md Open Questions)
- [x] 3.6 Implement free-space check and insufficient-storage warning (`StorageCheck`: 1.5x video transcode factor, margin = max(10%, 256 MB))
- [x] 3.7 Build export options screen with defaults and persistence (`ExportOptionsView`, `ExportOptionsStore`)
- [x] 3.8 Unit tests for estimate and storage-check logic (`SelectionTests`, 19 tests; the UI has no automated tests)

## 4. Zip Packaging (zip-packaging)

- [x] 4.1 Implement streaming zip writer: local headers with CRC patched after streaming (no data descriptors), store method, CRC-32
- [x] 4.2 Add Zip64 support for large entries and archives
- [x] 4.3 Implement part splitting at configured size with sequential naming
- [x] 4.4 Implement Windows-safe unique file naming and entry timestamps
- [x] 4.5 Implement central directory finalization and discard-unfinalized-part logic
- [x] 4.6 Tests: verify output with `unzip -t`, including a real >4 GB entry (opt-in: `EXPORTCORE_BIG=1 swift test --filter bigEntryOver4GBIsValid`)
- [ ] 4.7 Test peak memory stays bounded while writing a multi-GB archive
- [ ] 4.8 Verify a produced zip (including Zip64) opens in Windows Explorer and 7-Zip on the PC

## 5. Format Conversion (format-conversion)

- [x] 5.1 Implement ImageIO HEIC to JPG conversion with quality, orientation and EXIF preservation
- [x] 5.2 Implement P3 to sRGB conversion and PNG output option
- [x] 5.3 Implement GPS strip option
- [x] 5.4 Implement pass-through for JPEG/PNG/DNG sources
- [x] 5.5 Implement video remux for H.264/AAC and HEVC to H.264 transcode with progress and HDR tone mapping
- [x] 5.6 Handle Live Photo still-only and still-plus-video, and edited versus original resources
- [x] 5.7 Implement keep-original option
- [x] 5.8 Tests with sample HEIC, HEVC, HDR, Live Photo and edited assets; verify opening on Windows

## 6. Export Queue (export-queue)

- [x] 6.1 Implement coordinator actor with bounded fetch and conversion concurrency (`ExportCoordinator`, `AsyncLimiter`: 3 downloads, 1 conversion, 1 zip writer via `PackageSink`)
- [x] 6.2 Implement resource fetcher writing to temp files with progress callbacks (`ResourceFetcher`, streams via `requestData`; real iCloud fetch NOT yet run through the new code on a device)
- [x] 6.3 Implement stall watchdog (60 s), retry with backoff (3 attempts), and failure reasons (backoff 2 s then 8 s; `ExportConfiguration`)
- [x] 6.4 Wire fetch -> convert -> zip-append -> cleanup pipeline per asset (Live Photo still+video appended as two entries; temp files deleted per asset)
- [x] 6.5 Implement pause, resume, cancel, skip item, and retry-failed (pause lets in-flight assets finish; retry-failed writes a new zip part)
- [x] 6.6 Implement manifest persistence (atomic JSON) and resume-on-launch (`ExportStorage`; manifest saved at most once per second plus on discrete milestones; resume offered via alert in `SelectionRootView`; an unfinalized part is rebuilt, per D6)
- [x] 6.7 Implement foreground keep-awake, backgrounding checkpoint, and `BGContinuedProcessingTask` (iOS 26+) (`ExportSession`, `ContinuedExportTask`; builds, NOT yet run on a device: verify continued task with a real export and the pause-on-background fallback by hand)
- [x] 6.8 Implement thermal-state throttling and low-battery warning (serious -> 1 download and 1 conversion, critical -> hold; warning at under 20% battery, not charging, 1 GB or more)
- [x] 6.9 Unit tests for the coordinator with fake fetcher: stall, retry, failure isolation, resume (`ExportQueueTests`, 33 tests)
- [x] 6.10 Build export progress UI with per-item states and failed-items list (`ExportProgressView`, Start Export button in `ExportOptionsView`; builds, NOT yet run on a device, no automated UI tests)

## 7. Delivery (export-delivery)

- [x] 7.1 Implement HTTP server on `NWListener` serving part list page and file downloads with Range support (`DeliveryServer`, `HTTPByteRange`; serves only the export's listed parts, 200/206/416/HEAD, "Downloaded" marker per part; tested over loopback with `URLSession` in `DeliveryTests`, NOT yet run against a real Windows browser)
- [x] 7.2 Add one-time token, Wi-Fi interface binding, and automatic shutdown on leave/background (8-character random token (about 40 bits, typeable alphabet), preferred port 8080 with fallback, 403 without it; listener requires the Wi-Fi interface, or any interface for Personal Hotspot; `DeliveryModel`/`DeliveryView` stop it on leaving the screen and on `.background`; a stopped URL no longer responds, tested)
- [x] 7.3 Add Bonjour advertisement and always-visible IP URL with QR code (`_http._tcp` service named `EmailZip`, token not in the name; IP URL and QR shown first, `.local` URL second; `.local` on Windows still unverified)
- [x] 7.4 Build Send to PC screen with diagnostics (no Wi-Fi, permission denied, hotspot tip) (`DeliveryView`, `LocalNetwork`; permission denial is detected from the listener's `-65570` waiting error; builds, NOT yet run on a device: verify the denied path and the keep-screen-open note by hand)
- [x] 7.5 Implement share sheet / Save to Files / AirDrop for parts (`ShareLink` per part in `DeliveryView`; NOT yet run on a device)
- [x] 7.6 Implement Mail sharing with 20 MB limit and explanatory message (`MailPolicy`, `MailComposer`; explains the limit for larger parts and when Mail is not set up; NOT yet run on a device)
- [x] 7.7 Implement delete-exports cleanup and storage usage display (`ExportsView` reached from the Select screen toolbar: per-export size, total space used, swipe delete and Delete All with confirmation; `ExportStorage.storedExports()`; Send to PC is also linked from the export result)
- [ ] 7.8 End-to-end test: 5 GB export downloaded on Windows Chrome/Edge, verify file hashes

## 8. UI Polish and Accessibility

- [x] 8.1 Implement main flow navigation: Select, Options, Export, Send (the screens already existed from sections 3, 6 and 7; `SelectionRootView` is now the app root: Select -> Options -> Export progress (full-screen cover) -> Send to PC, plus the Exports list; the Spikes tab is now `#if DEBUG` only; builds, NOT yet run on a device)
- [x] 8.2 Add onboarding explaining permissions, keep-screen-open and Wi-Fi transfer (`OnboardingView`, shown once via `@AppStorage("hasSeenOnboarding")` and reopenable from the "How It Works" button on the Select screen; wording NOT yet reviewed on a device)
- [ ] 8.3 Add Dynamic Type, VoiceOver labels, and dark mode checks (code done, checks still open: `AdaptiveRow` stacks rows at accessibility text sizes; fixed-size monospaced font replaced by a text style; part buttons use `ViewThatFits`; album, video and export-row VoiceOver labels and a "Skip This Item" action; QR code forced black on white so it scans in dark mode; NOT verified: no screenshot or VoiceOver pass was done, so the largest-text and dark-mode check on every screen, and the VoiceOver pass, still have to be done by hand on the simulator or device)
- [x] 8.4 Add error and empty states throughout (empty library with a limited-access picker button, Exports empty state as an overlay, Start Export now shows why it is disabled; the authorization, no-Wi-Fi, local-network-denied, storage and export-failure states already existed from sections 3, 6 and 7; NOT run on a device)

## 9. Phase 1 Wrap-up (personal use)

- [ ] 9.1 Set `NSPhotoLibraryUsageDescription`, `NSLocalNetworkUsageDescription`, `NSBonjourServices` with final wording (needed in Phase 1 and reused in Phase 2)
- [ ] 9.2 Document the weekly re-install routine (Xcode run, or AltStore/SideStore) and warn in-app not to delete the app mid-export
- [ ] 9.3 Add a build flag isolating any capability unavailable on a free Personal Team
- [ ] 9.4 Real-world acceptance: export a large iCloud-only selection to the Windows PC and open the JPG/MP4 files without extra codecs
- [ ] 9.5 Review code against Phase 2 constraints: no private APIs, no third-party SDKs, no network calls other than user-initiated local transfer

## 10. Phase 2: App Store Release (app-store-compliance; start only after Phase 1 is satisfying)

- [ ] 10.1 Add `PrivacyInfo.xcprivacy` with required-reason APIs; validate archive with no warnings
- [ ] 10.2 Choose trademark-safe app name and final bundle id; design final icon
- [ ] 10.3 Publish privacy policy and support page (static site)
- [ ] 10.4 Join Apple Developer Program (paid) and create App Store Connect record (free, Data Not Collected label)
- [ ] 10.5 Enable any paid-only capabilities (e.g. background processing) behind the build flag and re-test
- [ ] 10.6 Write listing text, keywords, screenshots for required device sizes
- [ ] 10.7 Write review notes explaining local server and no-PC testing path
- [ ] 10.8 Upload to TestFlight, test on at least two iPhones and iOS versions with iCloud-only libraries
- [ ] 10.9 Submit for App Review and address feedback
