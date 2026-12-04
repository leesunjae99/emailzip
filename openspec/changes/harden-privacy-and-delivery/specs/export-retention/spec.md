## ADDED Requirements

### Requirement: Explicit file protection for exports
The system SHALL store each export's job directory with the file protection class `completeUntilFirstUserAuthentication`, so that export contents are encrypted at rest until the device is first unlocked after boot while background export can still write files with the phone locked.

#### Scenario: New export directory
- **WHEN** a job directory is prepared for a new export
- **THEN** its protection class is `completeUntilFirstUserAuthentication` and it remains excluded from backup

### Requirement: Offer deletion after complete transfer
When every zip part of an export has been fully sent over the Wi-Fi download page, the system SHALL ask the user whether to delete that export from the iPhone. The system MUST NOT delete an export without an explicit user confirmation.

#### Scenario: All parts sent
- **WHEN** every part has been fully downloaded from the Wi-Fi page
- **THEN** the app asks "Delete this export from your iPhone?" with Delete Export and Keep choices

#### Scenario: Some parts not sent
- **WHEN** at least one part has not been fully sent
- **THEN** no deletion prompt is shown

#### Scenario: User keeps the export
- **WHEN** the user chooses Keep
- **THEN** the export and its files are unchanged and the prompt does not reappear until the server is restarted

#### Scenario: User deletes the export
- **WHEN** the user chooses Delete Export
- **THEN** the server stops, all files of that export are removed, and the screen closes

### Requirement: Retention disclosure
The Exports screen SHALL state that exports are full-quality, unencrypted copies of the user's photos and videos and SHALL recommend deleting them once they are safe on the PC.

#### Scenario: Exports screen
- **WHEN** the user opens the Exports screen and at least one export exists
- **THEN** the footer text contains the disclosure and the recommendation

### Requirement: Accurate privacy statements
User-facing privacy text MUST NOT claim that nothing leaves the device while the app downloads originals from iCloud. It MUST say that EmailZip uploads nothing and that originals stored in iCloud may be downloaded to the iPhone for export.

#### Scenario: Photo permission explanation
- **WHEN** the app shows the photo access explanation or the system permission prompt
- **THEN** the text states that nothing is uploaded and that iCloud originals may be downloaded to this iPhone

#### Scenario: LAN-only statements stay
- **WHEN** the Wi-Fi transfer text says no data is sent over the internet
- **THEN** it refers only to the local download page
