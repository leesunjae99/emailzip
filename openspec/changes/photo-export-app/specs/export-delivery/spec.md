## ADDED Requirements

### Requirement: Local Wi-Fi download page
The system SHALL offer to serve finished zip parts from the phone over HTTP on the local network, displaying a URL and QR code that any PC browser can open to download the files, with no software required on the PC.

#### Scenario: PC downloads parts
- **WHEN** the user starts "Send to PC" and opens the displayed URL on a PC on the same network
- **THEN** the browser shows a page listing each part with name and size and a download link for each

#### Scenario: Download all
- **WHEN** the page is open on the PC
- **THEN** each part can be downloaded individually and the page indicates which have been fetched

### Requirement: Resumable downloads
The server SHALL support HTTP range requests so interrupted downloads can be resumed.

#### Scenario: Interrupted download resumed
- **WHEN** a browser resumes a partially downloaded part using a Range header
- **THEN** the server returns the remaining bytes with status 206

### Requirement: Address discovery with fallback
The system SHALL advertise the server via Bonjour and SHALL always display the numeric IP address URL as a fallback.

#### Scenario: Hostname does not resolve
- **WHEN** the PC cannot resolve the `.local` name
- **THEN** the displayed IP-based URL and QR code still work

### Requirement: Server access protection
The system MUST require a random one-time token in the URL, MUST serve only the current export's parts, and MUST run only while the transfer screen is active.

#### Scenario: Request without token
- **WHEN** a request is made without the valid token
- **THEN** the server responds with 403 and serves no files

#### Scenario: Transfer screen closed
- **WHEN** the user leaves the transfer screen or the app is backgrounded
- **THEN** the server stops and the URL no longer responds

### Requirement: Network diagnostics
The system SHALL detect when the phone is not on Wi-Fi and SHALL explain how to connect, including a tip about Personal Hotspot and client isolation.

#### Scenario: No Wi-Fi
- **WHEN** the user opens Send to PC without a Wi-Fi connection
- **THEN** the app shows guidance and offers the share sheet alternative

### Requirement: Local network permission handling
The system SHALL explain the local network permission before it is requested and SHALL handle denial gracefully.

#### Scenario: Permission denied
- **WHEN** the user denies local network access
- **THEN** the app explains the effect and offers the share sheet or Save to Files alternatives

### Requirement: Share sheet and Files delivery
The system SHALL let the user share finished zip parts through the iOS share sheet, including Save to Files, AirDrop and Mail.

#### Scenario: Save to Files
- **WHEN** the user selects a part and chooses Save to Files
- **THEN** the zip is saved to the chosen location

### Requirement: Email delivery limits
The system SHALL allow sharing to Mail only for parts within a conservative attachment size limit (20 MB) and SHALL otherwise explain that large exports should use Wi-Fi transfer or Files.

#### Scenario: Large part
- **WHEN** the user chooses email for a part larger than 20 MB
- **THEN** the app explains the limit and suggests alternatives instead of attaching

### Requirement: Post-delivery cleanup
The system SHALL let the user delete exported parts after delivery and SHALL show how much space they use.

#### Scenario: Delete exports
- **WHEN** the user taps Delete Exports and confirms
- **THEN** all parts for that export are removed and space is freed
