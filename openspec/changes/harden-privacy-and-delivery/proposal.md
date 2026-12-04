## Why

A security review of EmailZip found one real privacy bug and several weaknesses in the Wi-Fi delivery server. The bug: "Include location" is off but GPS still ends up in exports (Keep original photos, all videos). The weaknesses: the server speaks unencrypted HTTP behind a 40-bit token, has no abuse limits, and is reachable by more than the local network in hotspot mode. The app's promise is that photos only go where the user sends them, so these need to be closed before wider use (Phase 2 App Store release).

## What Changes

- **Fix GPS leak (bug):** honor "Include location = off" for photos exported with *Keep original*, for RAW/DNG photos (which are always passed through today), and for every video (MP4 conversion and keep-original). Photos are rewritten with the same type at maximum quality; videos are remuxed without re-encoding where possible.
- **Narrow "Keep original":** keep-original files are unmodified *except* that location metadata is removed when the user turned location off (HEIC/JPEG/PNG are rewritten at maximum quality in that case, so they are no longer byte-identical).
- **Token strength:** lengthen the delivery token from 8 to 16 characters (about 80 bits). The QR code, Copy Link and Share Link already remove the need to type it.
- **Server abuse limits:** cap concurrent connections, time out connections that never finish a request or stall while sending, and throttle a client address after repeated wrong-token requests (HTTP 429).
- **Local-only peers:** accept connections only from local/private peer addresses and prohibit the cellular interface, so Personal Hotspot mode cannot be reached from VPN or public addresses.
- **Response hardening:** sanitize the filename in `Content-Disposition`; add `Cache-Control: no-store`, `X-Content-Type-Options: nosniff` and `Referrer-Policy: no-referrer`.
- **Plain-HTTP warning:** tell the user in the Send-to-PC screen that the transfer is not encrypted and should only be used on a network they trust.
- **Retention:** when every part has been downloaded over Wi-Fi, offer to delete the export from the iPhone; state in the Exports screen that exports are unencrypted full-quality copies.
- **Accurate privacy wording:** replace "nothing leaves your device" with wording that says originals may be downloaded from iCloud to the iPhone, and that EmailZip itself sends nothing to any server.
- **Explicit file protection:** set the job directory protection class explicitly so it does not depend on the OS default.
- **BREAKING (minor):** with location off, a photo or video whose location cannot be removed fails with a clear reason instead of silently leaking location (most likely for some RAW formats).

## Capabilities

### New Capabilities
- `location-privacy`: location metadata is removed from every exported photo and video when the user disables "Include location", including keep-original and video paths.
- `delivery-security`: access-control, abuse-limit, transport-warning and response-hardening requirements for the local Wi-Fi download server.
- `export-retention`: how finished exports are protected at rest, when deletion is offered, and how privacy wording describes iCloud use.

### Modified Capabilities
<!-- None. openspec/specs/ is empty because `photo-export-app` is not archived yet. The new specs are additive and narrow, but do not replace, the `export-delivery` and `format-conversion` requirements in that change; see design.md "Relationship to photo-export-app". -->

## Impact

- Code: `ImageConverter.swift`, `VideoConverter.swift` (+ `VideoConversionOptions`), `FormatConversionErrors.swift`, `DeliveryServer.swift`, `ExportStorage.swift`, `ExportCoordinator.swift` (pass the option through), `DeliveryModel.swift`, `DeliveryView.swift`, `ExportsView.swift`, `SelectionRootView.swift`, `OnboardingView.swift`, `project.yml` (permission string).
- Tests: `FormatConversionTests.swift`, `DeliveryTests.swift` (token length test changes from 8 to 16).
- No new dependencies, no network or backend changes, no data-model migration.
- Existing completed exports on disk are unaffected; only new exports use the new behavior.

## Non-goals

- HTTPS or a self-signed certificate (browsers would show a certificate warning; see design).
- Encrypting or password-protecting the zip files (Windows Explorer cannot open AES zips).
- Automatic expiry/deletion of exports (risk of deleting the user's only copy).
- Removing the fixed port 8080 or the Bonjour advertisement (the token is the access control; see design).
- Removing the Apple Team ID from `project.yml` (not a secret).
- Changing the fallback to the temporary directory when Application Support cannot be created (this practically never fails; failing the whole app would be worse).
- Controlling what other apps or services do with a zip the user shares through the share sheet, AirDrop or Mail.
- Stripping non-GPS metadata (camera model, timestamps) from photos or videos.
