## Context

A review of the shipped code (see `proposal.md`) produced these findings. Each one maps to a decision below.

| # | Finding | Severity | Where |
|---|---------|----------|-------|
| F1 | "Include location = off" is ignored for *Keep original* photos and RAW/DNG: the file is copied byte for byte before the option is read. | High (privacy bug) | `ImageConverter.convert`, early `copyItem` |
| F2 | "Include location = off" is never read for videos (`VideoConversionOptions` has only `format`). | High (privacy bug) | `VideoConverter.convert` |
| F3 | Delivery server is plain HTTP; the token is the only protection. | Medium | `DeliveryServer` |
| F4 | Token is 8 chars from a 31-char alphabet (~40 bits); no throttling of wrong guesses. | Medium | `DeliveryServer.makeToken`, `handle` |
| F5 | No connection cap and no idle/stall timeouts. | Low-Medium (DoS on hostile LAN) | `accept`, `receiveRequest`, `stream` |
| F6 | Hotspot mode passes `interfaceType: nil`, so the listener is not restricted to one interface. | Low-Medium | `DeliveryModel.start` |
| F7 | Fixed port 8080 plus a Bonjour advertisement make the phone easy to find on a LAN. | Low | `DeliveryModel.start` |
| F8 | File name is interpolated into `Content-Disposition` unescaped; no `no-store` / `nosniff` headers. | Low (not exploitable today) | `serveFile`, `respond` |
| F9 | Finished exports are full-quality, unencrypted copies that stay until the user deletes them. | Medium | `ExportStorage`, `ExportsView` |
| F10 | UI says "Nothing leaves your device" although originals are downloaded from iCloud (`isNetworkAccessAllowed = true`). | Low (accuracy) | `SelectionRootView`, `project.yml` |
| F11 | Job directory protection class is implicit (OS default). | Low | `ExportStorage.prepareJobDirectory` |
| F12 | Export falls back to `temporaryDirectory` if Application Support fails; Team ID is in `project.yml`. | Informational | `ExportSession.init`, `project.yml` |

Constraints from `openspec/config.yaml` still apply: system frameworks only, no backend, no analytics, Phase 2 App Store rules, and the server must keep working with a stock PC browser and no software on the PC.

## Goals / Non-Goals

**Goals:**
- When the user turns location off, no exported photo or video carries location metadata, on every code path (F1, F2).
- Make guessing, flooding, or reaching the server from outside the local network impractical (F3-F6, F8).
- Make the transfer risk visible to the user and shorten how long full-quality copies stay on the phone (F3, F9).
- Make privacy statements in the UI accurate (F10).

**Non-Goals:**
- HTTPS, zip encryption, automatic expiry, removing the fixed port or Bonjour, stripping non-GPS metadata (see `proposal.md` Non-goals and the rationale below).
- Changing F12 (temp-directory fallback, Team ID). Both are recorded as accepted.

## Decisions

### D1. Remove GPS from Keep original photos with `AddImageFromSource` and a null GPS dictionary (F1)

Spike result (macOS, ImageIO), task 1.2:

| Approach | JPEG | PNG | HEIC | EXIF date kept |
|---|---|---|---|---|
| `CopyImageSource` + `kCGImageMetadataShouldExcludeGPS` | GPS removed | **GPS kept** | **GPS kept** | **lost for JPEG** |
| `CopyImageSource` + metadata tags nulled | GPS removed | **GPS kept** | **GPS kept** | yes |
| `AddImageFromSource` with `kCGImagePropertyGPSDictionary: kCFNull` | removed | removed | removed | yes |
| `AddImage` (re-encode) without the GPS dictionary | removed | removed | removed | yes |

So the lossless-rewrite idea does not work. The decision is to use `CGImageDestinationAddImageFromSource` with `kCGImagePropertyGPSDictionary` set to `kCFNull`, writing the **same type as the source**. EXIF, orientation and capture date are kept. When location is on, the existing plain `copyItem` stays.

This is a re-encode for HEIC (and possibly JPEG), so the file is not byte-identical; it is written at `kCGImageDestinationLossyCompressionQuality = 1.0` to keep visible loss to a minimum. This only happens when the user turned location off, which is an explicit privacy request that outranks byte-identical output.

RAW/DNG: ImageIO cannot write DNG (not in `CGImageDestinationCopyTypeIdentifiers`), so GPS cannot be removed. The converter reads the source's GPS dictionary: no GPS means plain copy; GPS present with location off means the asset **fails closed** with `FormatConversionError.cannotRemoveLocation`. Any other unreadable or unwritable case also fails closed. The alternative of copying anyway would repeat the bug.

The JPG and PNG branches already require `includeLocation == true` before copying and otherwise go through `AddImage` without GPS, so they are correct and unchanged.

*Alternatives:* `CopyImageSource` (lossless, but it does not remove GPS from PNG/HEIC, spike above); hand-editing the TIFF/EXIF bytes of a DNG (fragile, out of scope).

### D2. Remove location from video with `AVAssetExportSession.metadataItemFilter = .forSharing()` (F2)

`VideoConversionOptions` gets `includeLocation`, passed from `ExportCoordinator` like the image options. When it is false:
- *MP4 path:* set `metadataItemFilter = AVMetadataItemFilter.forSharing()` on the existing export session. The passthrough preset still remuxes without re-encoding.
- *Keep original path:* instead of `copyItem`, run a passthrough export with the same filter. The container follows the destination extension (`.mov` stays QuickTime, `.mp4` and `.m4v` stay MPEG-4), so the "keep original" file name is unchanged. This path never falls back to a re-encoding preset; if passthrough is not available the asset fails closed.
- *Verification:* after a location-off export, the output is read back and rejected (file deleted, asset failed with `cannotRemoveLocation`) if it still contains a location metadata item.

When location is on, behavior is unchanged (plain copy / existing session).

Spike result (macOS, synthetic `.mov` with location, make and creation date), task 1.1: with `forSharing()`, `com.apple.quicktime.location.ISO6709` (`.mov`) and `uiso/loci` (`.mp4`) were removed for both the passthrough and highest-quality presets, and passthrough export completed. The creation date was kept in both containers. The make was kept in `.mov`. So the filter removes location without touching the date. Real iPhone files carry more keys (accuracy, location name), so this still needs the on-device check in task 7.4.

*Alternatives:* build `exportSession.metadata` manually from `asset.metadata` minus `com.apple.quicktime.location.*`. Rejected: Apple does not document that it replaces rather than adds to the source metadata, and the keys vary by capture app.

### D3. 16-character token, same alphabet (F4)

`tokenLength` goes from 8 to 16 (31^16, about 79 bits), still from the readable alphabet. The existing QR code, Copy Link and Share Link mean nobody types it, and the URL is 8 characters longer. Throttling (D5) is defence in depth; the token length is the main control.

*Alternatives:* longer alphabet (mixed case, symbols). Rejected: the alphabet exists so a person can read the URL aloud or retype it if they must; more length gives the same strength without hurting that.

### D4. Peer-address allow-list and no cellular (F6)

Hotspot mode keeps `interfaceType = nil` (the bridge interface type is not `.wifi`), so the listener can be reached from more than one interface. Two guards:
1. `parameters.prohibitedInterfaceTypes = [.cellular]` for every mode.
2. On every new connection, read `connection.endpoint` (`.hostPort`) and accept only local peers: IPv4 `10/8`, `172.16/12` (covers the `172.20.10.x` hotspot range), `192.168/16`, link-local `169.254/16`, loopback `127/8`; IPv6 loopback `::1`, link-local `fe80::/10`, unique-local `fc00::/7`; IPv4-mapped IPv6 is unwrapped first. Anything else is cancelled before reading a byte. The check is a pure function (`PeerAddress.isLocal(_:)`) so it is unit-testable.

`.other` (VPN) is not prohibited as an interface type, because Personal Hotspot's bridge interface might be classified that way and prohibiting it would break the feature. The peer-address check covers VPN traffic from public addresses; CGNAT/Tailscale (`100.64/10`) peers are rejected on purpose.

### D5. Connection cap, timeouts, and wrong-token throttling (F5, F4)

All on the server's existing serial queue, no new threads:
- **Cap:** at most 16 open connections. A 17th is cancelled immediately.
- **Request timeout:** a connection must deliver its complete request head within 10 s, otherwise it is cancelled (a `DispatchWorkItem` armed in `accept`, cancelled in `handle`).
- **Send-stall timeout:** while streaming a file, if one chunk send is not processed within 30 s the connection is cancelled (re-armed per chunk).
- **Throttle:** failures (403) are counted per remote host. After 10 within 60 s, that host gets `429 Too Many Requests` with `Retry-After: 60` for 60 s without any route lookup. The table is bounded at 256 hosts (oldest dropped) so an attacker cannot grow memory.

A browser opens a few parallel connections for the index and several downloads, so 16 leaves headroom. Constants live in one struct so tests can shrink them.

### D6. Response hardening (F8)

- `Content-Disposition` filename is reduced to `[A-Za-z0-9._-]` (other characters become `_`) via one helper used for the header. Real part names (`EmailZip-001.zip`) are unchanged.
- Every response gets `Cache-Control: no-store`, `X-Content-Type-Options: nosniff`, `Referrer-Policy: no-referrer`. The index also gets `Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'`.

### D7. Warn about plain HTTP instead of adding HTTPS (F3)

HTTPS needs a certificate the PC browser trusts. A self-signed one shows a full-page warning on every PC and trains the user to click through, which is worse than an honest note. So the page stays HTTP and the app tells the truth:
- Before starting (idle) and while serving, show: *"This page is not encrypted. Anyone on the same Wi-Fi could intercept the files. Use it on networks you trust; on public or shared Wi-Fi, use Personal Hotspot or Share instead."*
- When `networkKind == .hotspot` (the phone's own network) the text is the softer variant, since the user controls who can join.

### D8. Offer deletion after transfer, never auto-delete (F9)

`DeliveryModel.fetched` becomes "every part was fully sent". When `fetched` covers all part names, `DeliveryView` shows a confirmation: *"All files were sent to your PC. Delete this export from your iPhone?"* with **Delete Export** and **Keep**. Delete stops the server, calls `ExportStorage.removeJob`, and dismisses the screen.

"Sent" means the iPhone finished sending, not that the PC saved the file, so deletion always needs an explicit tap. The Exports screen footer is reworded to say that zips are full-quality, unencrypted copies of the user's photos and should be deleted once safe on the PC.

*Alternatives:* automatic delete after transfer; time-based expiry. Rejected: either can destroy the only copy if a browser download fails after the server finished sending.

### D9. Explicit file protection `completeUntilFirstUserAuthentication` (F11)

`prepareJobDirectory` sets `FileProtectionType.completeUntilFirstUserAuthentication` on the job directory (files created inside inherit it). It is applied with `try?` because it is unsupported on the macOS test host.

`.complete` is rejected: files would be unreadable and unwritable while the phone is locked, which would break the background continued export that is a core feature. The server only runs with the phone unlocked in the foreground, so it is unaffected either way.

### D10. Accurate privacy wording (F10)

Replace "Nothing leaves your device otherwise" in `SelectionRootView` and the matching `NSPhotoLibraryUsageDescription` in `project.yml` with: *"EmailZip reads your photos and videos only to export them to the destination you choose. It never uploads them anywhere. Originals stored in iCloud may be downloaded to this iPhone first."* The Wi-Fi texts that say "nothing is sent over the internet" are correct (the server is LAN-only) and stay.

### D11. Accepted, with reasons (F7, F12)

- **Fixed port 8080 / Bonjour:** the token, not obscurity, is the access control. A stable port keeps the printed address predictable, and Bonjour is what makes the `.local` name work. The advertised name stays `EmailZip` and never contains the token.
- **Temp-directory fallback:** failing to create Application Support practically never happens; the alternative is an app that cannot export at all.
- **Team ID in `project.yml`:** an identifier, not a credential.

### Relationship to `photo-export-app`

`openspec/specs/` is empty because `photo-export-app` is not archived. This change adds three capabilities and does not re-state that change's requirements. Two sentences in it would otherwise conflict, so a one-line scenario update is made there: *Keep original option* ("packaged unmodified") gains "except location metadata when location is off". The *Server access protection* token requirement is satisfied by D3 and is not changed.

## Risks / Trade-offs

- [`forSharing()` may strip other metadata besides location from real iPhone videos] → It is applied only when location is off, the spike showed the creation date survives, and users who keep location on get untouched files.
- [Keep original with location off re-encodes HEIC/JPEG/PNG, so it is no longer byte-identical] → Written at maximum quality with the same type, orientation and EXIF date; only happens when the user turned location off.
- [DNG/RAW photos that carry GPS cannot be cleaned, so those assets fail when location is off] → The failure has a clear reason ("cannot remove location from this file; turn on Include location or skip it") and does not stop the batch. Most iPhone ProRAW files carry GPS, so users with location off will see these failures; that is the intended fail-closed behavior.
- [Passthrough `.mov` export for keep-original video is slower than a copy and can fail on exotic files] → Only used when location is off; failure is isolated per asset like any conversion failure.
- [Rate limiting by address can lock out a legitimate PC after typos] → The threshold is 10 failed requests in 60 s, the lock lasts 60 s, and a correct URL (from the QR code) never fails.
- [Peer allow-list excludes unusual but legitimate setups, for example a routed corporate subnet using public IPs] → Those users can use Personal Hotspot or Share; the failure mode is a refused connection, not a leak.
- [HTTP remains sniffable on a hostile network] → Cannot be removed without HTTPS (D7); mitigated by the warning, the 80-bit token that is useless once the server stops, and the server being short-lived.
- [Timeouts could cut off a slow PC download] → The 30 s limit applies per chunk (512 KB), not per file, and range requests let the browser resume.

## Migration Plan

No data migration. Existing exports on disk are served and shown as before; file protection is applied to new job directories only. Rollback is reverting the change; nothing persisted depends on the new behavior. The token length change is invisible to users (the URL is new on every start).

## Open Questions

1. ~~Which metadata does `forSharing()` remove?~~ Answered by the spike for a synthetic file (location removed, creation date kept). Still to confirm on a real iPhone recording (task 7.4).
2. For RAW photos where GPS cannot be removed, should the app offer "include anyway" per asset? Current decision: no, fail closed. Revisit if users with ProRAW complain.
