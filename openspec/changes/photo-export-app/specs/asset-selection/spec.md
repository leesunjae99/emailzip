## ADDED Requirements

### Requirement: Photo library permission
The system SHALL request read access to the photo library with a purpose string explaining that photos are only exported to the user's chosen destination, and SHALL handle every authorization state.

#### Scenario: Full access granted
- **WHEN** the user grants full library access
- **THEN** the app shows the entire library for selection

#### Scenario: Limited access granted
- **WHEN** the user grants limited access
- **THEN** the app shows only the permitted assets and offers a control to manage the limited selection

#### Scenario: Access denied
- **WHEN** the user denies access or access is restricted
- **THEN** the app explains why access is needed and offers a button that opens the system Settings page for the app

### Requirement: Asset selection methods
The system SHALL let users select assets by album, by date range, by media type (photos, videos), and by manual multi-select, and SHALL support select-all within a view.

#### Scenario: Select an album
- **WHEN** the user chooses an album and taps Select All
- **THEN** every photo and video in that album is added to the selection and the count is shown

#### Scenario: Select by date range
- **WHEN** the user sets a start and end date
- **THEN** only assets with a creation date inside the range are selected

#### Scenario: Manual deselect
- **WHEN** the user taps a selected asset
- **THEN** the asset is removed from the selection and totals update

### Requirement: Size estimate and iCloud status
The system SHALL display the number of selected assets, an estimated output size, and how many selected originals are not stored on the device.

#### Scenario: Estimate shown before export
- **WHEN** the user has a non-empty selection
- **THEN** the app shows item count, estimated total size, and count of items that must be downloaded from iCloud

#### Scenario: Estimate unavailable for an asset
- **WHEN** the size of an asset's resource cannot be determined
- **THEN** the app includes it in the count, marks the total as approximate, and does not block the export

### Requirement: Free storage check
The system MUST compare the estimated required space with available device storage before starting an export and SHALL warn the user when space is insufficient.

#### Scenario: Insufficient storage
- **WHEN** estimated required space exceeds available space
- **THEN** the app shows how much more space is needed and offers to reduce the selection or lower the zip part size, and does not start automatically

#### Scenario: Sufficient storage
- **WHEN** available space exceeds the estimate with margin
- **THEN** the user can start the export without a warning

### Requirement: Export options
The system SHALL let the user choose photo format (JPG default, PNG, or keep original), video format (MP4 H.264 default or keep original), whether to include location metadata, Live Photo handling (still only default, or still plus video), and zip part size before starting.

#### Scenario: Defaults applied
- **WHEN** the user opens the options for the first time
- **THEN** photos are set to JPG, videos to MP4, location metadata included, Live Photos to still only, and part size to 2 GB

#### Scenario: Options persisted
- **WHEN** the user changes options and later starts a new export
- **THEN** the previous choices are preselected
