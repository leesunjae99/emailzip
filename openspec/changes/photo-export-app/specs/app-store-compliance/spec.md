## ADDED Requirements

> Phasing: the privacy-by-design and permission-string requirements apply from Phase 1 (personal use on a free Personal Team). Manifest validation, policy hosting, metadata, and review readiness apply in Phase 2 (App Store release).

### Requirement: Free with no data collection
The app SHALL be free to download and use, SHALL NOT include ads, in-app purchases, accounts, third-party analytics or tracking SDKs, and SHALL NOT transmit user photos or personal data off the device except to the destination the user chooses.

#### Scenario: No network use without user action
- **WHEN** the app is used without starting a PC transfer
- **THEN** it makes no network requests

### Requirement: Privacy manifest and label
The app MUST include a privacy manifest (`PrivacyInfo.xcprivacy`) declaring no tracking and all required-reason API usage, and the App Store privacy label MUST be "Data Not Collected".

#### Scenario: Archive validation
- **WHEN** the app is archived and validated in Xcode
- **THEN** no privacy manifest warnings are reported

### Requirement: Permission purpose strings
The app MUST provide clear, accurate usage descriptions for photo library access and local network access, and MUST declare its Bonjour service types.

#### Scenario: Permission prompts
- **WHEN** the system shows a permission prompt
- **THEN** the text explains that data stays on the device or the local network and is only used for export

### Requirement: Privacy policy and support page
The app SHALL link to a publicly hosted privacy policy and support contact in the App Store listing and within the app.

#### Scenario: Policy reachable
- **WHEN** a reviewer opens the privacy policy URL
- **THEN** a page stating that no data is collected is shown

### Requirement: Trademark-safe naming and assets
The app name, subtitle, keywords and icon MUST NOT use Apple trademarks or imply Apple affiliation.

#### Scenario: Metadata review
- **WHEN** listing metadata is prepared
- **THEN** it contains no "Photos", "iCloud" or "Apple" in the name and describes compatibility only in descriptive text

### Requirement: Review readiness
The submission SHALL include review notes explaining the local server feature and how to test without a PC, and SHALL be validated on a physical device with iCloud-only assets before submission.

#### Scenario: Reviewer without a PC
- **WHEN** the reviewer cannot use a second device
- **THEN** the notes direct them to the share sheet / Save to Files path which fully demonstrates the export

### Requirement: Accessibility and device support
The app SHALL support Dynamic Type, VoiceOver labels on primary controls, dark mode, and all iPhone sizes running the minimum supported iOS version.

#### Scenario: Large text
- **WHEN** the user sets the largest accessibility text size
- **THEN** primary screens remain usable without clipped controls
