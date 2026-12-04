## ADDED Requirements

### Requirement: Streaming zip creation
The system SHALL append each processed file to a zip archive on disk as soon as it is ready, streaming data in chunks so memory use does not grow with archive size.

#### Scenario: Large export
- **WHEN** an export totals more than 10 GB
- **THEN** peak memory use stays bounded independent of total size

### Requirement: Standard-compliant, Windows-compatible zip
The system SHALL produce archives that open with Windows Explorer and common tools, using store (no compression) method with correct CRC-32, and SHALL use Zip64 structures when any file or archive exceeds classic zip limits.

#### Scenario: Open on Windows
- **WHEN** a produced zip is opened in Windows Explorer or 7-Zip
- **THEN** all files extract with matching content and no error

#### Scenario: Archive over 4 GB or file over 4 GB
- **WHEN** an archive or entry exceeds 4 GB
- **THEN** Zip64 fields are written and the archive remains valid

### Requirement: Split into independent parts
The system SHALL split output into multiple independent zip files when the configured part size (default 2 GB) would be exceeded, with each part being a complete standalone archive.

#### Scenario: Export exceeds part size
- **WHEN** packaged data would exceed the part size
- **THEN** the current part is finalized and a new part is started, named in sequence (e.g. `export-001.zip`, `export-002.zip`)

#### Scenario: Single file larger than part size
- **WHEN** one file is larger than the part size
- **THEN** it is placed alone in its own part

### Requirement: Safe file names
The system SHALL generate unique entry names containing no characters illegal on Windows (`<>:"/\|?*`), no reserved device names, and preserving original file names where available, adding a numeric suffix on collisions.

#### Scenario: Duplicate names
- **WHEN** two assets have the same original file name
- **THEN** the second receives a numeric suffix and both are present in the archive

#### Scenario: Illegal characters
- **WHEN** an original name contains illegal characters
- **THEN** they are replaced with a safe character in the entry name

### Requirement: Entry timestamps
The system SHALL set each zip entry's modification time to the asset's creation date.

#### Scenario: Timestamp preserved
- **WHEN** a file is extracted on Windows
- **THEN** its modified date reflects the original capture date

### Requirement: Archive integrity
The system MUST finalize each part with a valid central directory only after all its entries are fully written, and MUST NOT present an unfinalized part for delivery.

#### Scenario: Interruption during a part
- **WHEN** the app is interrupted before a part is finalized
- **THEN** the partial part is discarded and rebuilt on resume, and is never offered as a download

### Requirement: Temporary file cleanup
The system SHALL delete intermediate downloaded and converted files immediately after they are appended to a zip, and SHALL remove all temporary data when an export is cancelled or finished.

#### Scenario: After append
- **WHEN** a file has been appended to the archive
- **THEN** its temporary source file is deleted
