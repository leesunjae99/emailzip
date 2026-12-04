## 1. Spike: video and RAW location removal (risky, do first)

- [x] 1.1 Write a throwaway test or script that exports a `.mov` containing `com.apple.quicktime.location.ISO6709` through `AVAssetExportSession` with `metadataItemFilter = .forSharing()` for both `.mp4` and `.mov` output, and record which metadata items survive (location, creation date, make/model). Put the findings in design.md under Open Questions item 1.
- [x] 1.2 Check that `CGImageDestinationCopyImageSource` with `kCGImageMetadataShouldExcludeGPS: true` removes GPS from a HEIC, a JPEG, a PNG and a DNG fixture without changing decoded pixels. Record which formats are unsupported. (Result: it does not work for PNG/HEIC; `AddImageFromSource` with a null GPS dictionary does; DNG cannot be written.)
- [x] 1.3 If either spike fails, update design.md D1/D2 with the fallback before continuing.

## 2. Photo location privacy (location-privacy)

- [x] 2.1 Add `FormatConversionError.cannotRemoveLocation(URL)` with a user-readable description that mentions location.
- [x] 2.2 In `ImageConverter.convert`, when `includeLocation == false` and the file is a Keep original passthrough, write the destination with `CGImageDestinationAddImageFromSource` (same type as the source, `kCGImagePropertyGPSDictionary: kCFNull`, quality 1.0); for RAW/DNG, copy when the source has no GPS dictionary and throw `cannotRemoveLocation` when it has one or cannot be read. Throw `cannotRemoveLocation` if the destination cannot be created or finalized. Keep `copyItem` when `includeLocation == true`.
- [x] 2.3 Add tests in `FormatConversionTests.swift`: Keep original HEIC, JPEG and PNG with location off have no GPS and keep type, size, orientation and EXIF date; a DNG-named file without GPS is copied; a DNG-named file with GPS throws `cannotRemoveLocation`; location on is byte-identical.

## 3. Video location privacy (location-privacy)

- [x] 3.1 Add `includeLocation` to `VideoConversionOptions` (default `true`, set from `ExportOptions` in `init(options:)`); `ExportCoordinator` already passes the options, so check it needs no change.
- [x] 3.2 In `VideoConverter.convert`, set `exportSession.metadataItemFilter = AVMetadataItemFilter.forSharing()` on the MP4 path when `includeLocation == false`.
- [x] 3.3 In `VideoConverter.convert`, for Keep original with `includeLocation == false`, run a passthrough export to `.mov` with the same filter instead of `copyItem`; throw `videoExportFailed` / `cannotRemoveLocation` and delete the partial output on failure. Keep `copyItem` when location is on.
- [x] 3.4 Add tests: MP4 and keep-original outputs contain no location metadata items when off; H.264 source stays passthrough; location on leaves metadata untouched.
- [x] 3.5 Check the Live Photo paired video goes through the same path (it uses `VideoConverter` via the coordinator).

## 4. Delivery server hardening (delivery-security)

- [x] 4.1 Change `tokenLength` to 16 and update the `tokensAreShortTypeableAndUnique` test (rename to reflect strength; assert 16 chars, alphabet, uniqueness). Update the doc comment on `makeToken` with the new entropy.
- [x] 4.2 Add `PeerAddress.isLocal(_:)` (pure function over IPv4/IPv6 strings or `NWEndpoint.Host`, unwrapping IPv4-mapped IPv6) with a unit test table covering each range, the boundaries (172.15/172.16/172.31/172.32, 100.64), and IPv6 cases.
- [x] 4.3 In `DeliveryServer.accept`, reject connections whose peer is not local before reading, and set `parameters.prohibitedInterfaceTypes = [.cellular]` in `startListener`. Add a `ServerLimits` struct (max connections 16, request timeout 10 s, send-stall timeout 30 s, throttle 10 per 60 s, lock 60 s, table size 256) passed to `init` with defaults so tests can shrink it.
- [x] 4.4 Enforce the connection cap in `accept` and arm a request-timeout `DispatchWorkItem` per connection, cancelled when the head is handled or the connection ends.
- [x] 4.5 Arm and re-arm a send-stall timeout around each `connection.send` in `serveFile` and `stream`, and cancel it when the stream ends.
- [x] 4.6 Add the per-host throttle: count 403 responses per remote host, answer 429 with `Retry-After: 60` while locked, bound the table to 256 entries (drop oldest), expire entries after the window. Keep all state on `queue`.
- [x] 4.7 Add a `sanitizedFilename` helper, use it for `Content-Disposition`, and add `Cache-Control`, `X-Content-Type-Options` and `Referrer-Policy` to every response (and `Content-Security-Policy` to the index) through one shared header list in `respond` and `serveFile`.
- [x] 4.8 Add loopback server tests: headers present on 200/206/403/404/416; unsafe filename sanitized; wrong-token throttle gives 429 then recovers (use a short window); connection cap; silent client closed after the request timeout; each with shrunken `ServerLimits`.

## 5. Delivery UI and retention (delivery-security, export-retention)

- [x] 5.1 In `DeliveryView`, add the unencrypted-transfer warning in the idle section (above Start) and in `serving`, with the shorter text when `model.networkKind == .hotspot`.
- [x] 5.2 In `DeliveryModel`, expose `allPartsSent` (every part name in `fetched`) and a one-shot `deletePromptDismissed` flag reset in `start()`.
- [x] 5.3 In `DeliveryView`, show a confirmation dialog when `allPartsSent && !deletePromptDismissed`: Delete Export (stop server, `storage.removeJob`, dismiss the view) and Keep (set `deletePromptDismissed`).
- [x] 5.4 In `ExportsView`, reword the footer to state exports are full-quality, unencrypted copies and recommend deleting them once safe on the PC.
- [x] 5.5 Add a `DeliveryModel` test or a storage-level test that deleting after transfer removes the job directory and that Keep does not.

## 6. Storage protection and wording (export-retention)

- [x] 6.1 In `ExportStorage.prepareJobDirectory`, set `FileAttributeKey.protectionKey` to `.completeUntilFirstUserAuthentication` on the job directory with `try?` (not supported on the macOS test host), keeping the backup exclusion. Add a test that the call still succeeds on the test host.
- [x] 6.2 Replace the "Nothing leaves your device otherwise" text in `SelectionRootView` and the `INFOPLIST_KEY_NSPhotoLibraryUsageDescription` in `project.yml` with the iCloud-accurate wording from design D10. Check `OnboardingView` for other claims and leave the LAN-only statements as they are.
- [x] 6.3 Update `openspec/changes/photo-export-app/specs/format-conversion/spec.md` *Keep original option* scenario with "except location metadata when location is off".

## 7. Validation

- [x] 7.1 Run `cd Packages/ExportCore && swift test`; all new and existing tests pass with no new warnings.
- [x] 7.2 Run `./run-tests.sh` (XcodeGen, package tests, simulator build); it ends with the success message.
- [x] 7.3 Run `openspec validate harden-privacy-and-delivery` with no errors.
- [ ] 7.4 Manual device checks, because the simulator cannot reproduce them: (a) export a geotagged HEIC and a geotagged video with location off and confirm with `exiftool` or Windows Properties that no GPS remains; (b) download from a Windows PC over Wi-Fi and over Personal Hotspot; (c) confirm the delete prompt after all parts download and that Keep leaves files in place; (d) confirm an unreadable-LAN case: a request from a VPN/public address is refused.
