## Why

Getting photos and videos from an iPhone onto a Windows PC is slow and unreliable. Apple Photos stalls during iCloud original downloads ("Preparing..."), gives no per-item control, and exports HEIC/HEVC files that Windows handles poorly. AirDrop is unavailable on a PC. A dedicated on-device exporter can make every download retryable, convert to universal formats, and hand the result to the PC over the local network. The app is built first for personal use, installed on the author's own iPhone with a free Apple ID (no paid membership). It is designed from the start so that it can later be released free on the App Store for others with the same problem.

## What Changes

- New native iOS app (Swift/SwiftUI) that reads the Photos library via PhotoKit, with no backend.
- Users select photos/videos (by album, date range, or manual pick) and see a size estimate and free-space check before starting.
- Each asset is downloaded as an independent queued job (limited concurrency, per-item progress, automatic retry, skip-and-continue on stalls) so one stuck iCloud item never blocks the batch.
- Assets are converted for PC compatibility: HEIC to JPG (or PNG), HEVC/MOV to H.264 MP4, Live Photos to still (optionally plus video).
- Converted files are streamed into zip archives on disk (store mode, Zip64, auto-split into parts) so memory stays flat for 10+ GB exports.
- Delivery to the PC via a temporary local Wi-Fi web page served by the phone (primary), with the iOS share sheet, Save to Files and email as secondary options.
- Export jobs are resumable after app relaunch or interruption.
- Delivered in two phases:
  - **Phase 1 (personal use):** build and sideload with a free Apple "Personal Team" via Xcode. Covers all functional capabilities. Accepts the free-tier limits (re-install every 7 days, limited capabilities).
  - **Phase 2 (App Store):** join the Apple Developer Program, then add privacy manifest, "Data Not Collected" privacy label, privacy policy, review notes, and TestFlight, and submit. The app stays free with no ads, IAP, accounts, or analytics.
- Phase 1 code follows Phase 2 constraints (no private APIs, system codecs only, no tracking, clear permission strings) so no rework is needed to ship.

## Capabilities

### New Capabilities
- `asset-selection`: Photo permission handling (including limited access) and choosing which photos/videos to export, with size estimation and storage checks.
- `export-queue`: Per-asset download queue from iCloud/local with concurrency, retries, skip, progress, persistence and resume.
- `format-conversion`: Converting HEIC to JPG/PNG and HEVC/MOV to MP4, including Live Photo and metadata handling.
- `zip-packaging`: Streaming zip creation with Zip64 and splitting into parts, without loading content into memory.
- `export-delivery`: Getting finished archives to the user's PC via local Wi-Fi server, share sheet, Save to Files and email.
- `app-store-compliance`: Privacy, permissions and metadata requirements for App Store approval of a free, no-data-collection app (applies in Phase 2; privacy-by-design parts apply from Phase 1).

### Modified Capabilities

(none - new project, no existing specs)

## Non-goals

- No cloud upload, hosted download links, accounts, or any server component.
- No ads, in-app purchases, subscriptions, or analytics/tracking SDKs.
- No Mac, iPad-optimized, or Android versions in this change.
- No photo editing, organization, or deduplication features.
- No PNG as the default photo format (JPG default; PNG optional because files are much larger).
- No localization beyond English in this change.
- No paid Apple Developer membership, TestFlight, or App Store submission in Phase 1.

## Impact

- New Xcode project (greenfield); no existing code affected.
- Phase 1 needs only a Mac with Xcode, a free Apple ID (Personal Team), and an iPhone with Developer Mode enabled. Free-tier limits: installed builds expire after 7 days and must be re-installed from Xcode, a maximum of 3 sideloaded apps per device, and some capabilities are unavailable.
- Phase 2 requires an Apple Developer Program membership (paid, USD 99/year) to use TestFlight and publish, even though the app is free.
- Permissions/entitlements: Photo Library read access (`NSPhotoLibraryUsageDescription`), Local Network (`NSLocalNetworkUsageDescription` and `NSBonjourServices`), background processing.
- App Review risks to address up front: justification for local network use, accurate privacy label, and no misleading use of the "Photos" or "iCloud" names or Apple trademarks in the app name or icon.
- Dependencies: system frameworks only where possible; a zip writer will be implemented in-house or via a small, vetted Swift package (decision in design.md).
- Testing requires a physical iPhone with iCloud Photos "Optimize Storage" enabled.
