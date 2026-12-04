## ADDED Requirements

### Requirement: Independent per-asset jobs
The system SHALL process each selected asset as an independent job so that the failure or stall of one asset never prevents other assets from being processed.

#### Scenario: One asset fails
- **WHEN** one asset fails permanently after retries
- **THEN** that asset is marked failed and the export continues with the remaining assets

#### Scenario: Batch completes with failures
- **WHEN** all jobs have finished and some failed
- **THEN** the app reports how many succeeded and failed and lists the failed items

### Requirement: iCloud original download
The system SHALL fetch the original resources of each asset, allowing network access so that assets stored only in iCloud are downloaded, and SHALL write fetched data to files on disk rather than holding it in memory.

#### Scenario: Asset stored only in iCloud
- **WHEN** a job targets an asset whose original is not on the device
- **THEN** the original is downloaded from iCloud and written to a temporary file

#### Scenario: Large video
- **WHEN** a video larger than available memory is fetched
- **THEN** memory usage stays bounded because data is streamed to disk

### Requirement: Bounded concurrency
The system SHALL limit concurrent downloads (default three) and conversions (default one) to bound memory, CPU, thermal load and network usage.

#### Scenario: Many assets queued
- **WHEN** hundreds of assets are queued
- **THEN** no more than the configured number of downloads and conversions run at the same time

### Requirement: Stall detection and retry
The system MUST detect a download that makes no progress for 60 seconds, cancel it, and retry up to three attempts with increasing delay before marking it failed.

#### Scenario: Download stalls
- **WHEN** a download reports no progress for 60 seconds
- **THEN** it is cancelled and retried automatically and the UI indicates the retry

#### Scenario: Retries exhausted
- **WHEN** three attempts have failed
- **THEN** the asset is marked failed with a reason and the queue moves on

### Requirement: Progress reporting
The system SHALL show overall progress (items completed of total and bytes) and per-item state (waiting, downloading with percent, converting, packaging, done, failed, skipped).

#### Scenario: Live progress
- **WHEN** an export is running
- **THEN** the UI updates overall and per-item progress at least once per second while data is flowing

### Requirement: Pause, cancel, skip and retry-failed
The system SHALL let the user pause and resume the export, cancel it, skip an individual item, and retry all failed items after the run.

#### Scenario: Skip a stuck item
- **WHEN** the user skips an item that is downloading
- **THEN** its download is cancelled, it is marked skipped, and the queue continues

#### Scenario: Retry failed
- **WHEN** the user taps Retry Failed after a run
- **THEN** only failed items are re-queued and added to a new or open zip part

#### Scenario: Cancel
- **WHEN** the user cancels the export and confirms
- **THEN** all work stops and temporary files are removed

### Requirement: Persistence and resume
The system SHALL persist job state after every state change and, after the app is terminated or relaunched, SHALL offer to resume the unfinished export without redoing completed assets.

#### Scenario: App killed mid-export
- **WHEN** the app is terminated during an export and relaunched
- **THEN** it offers to resume, and assets already packaged in finalized parts are not processed again

### Requirement: Background and foreground behavior
The system SHALL keep the screen awake during active exports and, where supported (iOS 26+), SHALL use a continued processing task so the export can proceed when the app leaves the foreground. Where background execution is not available, the system MUST pause safely when backgrounded and resume when foregrounded.

#### Scenario: User switches apps on supported OS
- **WHEN** the user leaves the app during an export on iOS 26 or later
- **THEN** the export continues under a system-visible task with progress

#### Scenario: User switches apps on older OS
- **WHEN** the user leaves the app during an export on an OS without continued processing
- **THEN** the current asset is finished or checkpointed, the manifest is saved, and work resumes when the app returns

### Requirement: Thermal and battery protection
The system SHALL reduce concurrency or pause when the device thermal state is serious or critical, and SHALL warn the user when starting a large export on low battery without power.

#### Scenario: Device overheats
- **WHEN** thermal state becomes serious
- **THEN** conversion concurrency is reduced to one and the user is informed
