## ADDED Requirements

### Requirement: HEIC to JPG conversion
The system SHALL convert HEIC/HEIF photos to JPEG by default, using system frameworks, with quality of 0.9 unless configured otherwise.

#### Scenario: HEIC photo exported
- **WHEN** a HEIC photo is exported with default options
- **THEN** the output is a valid `.jpg` that opens on a stock Windows PC with correct orientation

#### Scenario: Already JPEG
- **WHEN** the source photo is already JPEG
- **THEN** it is included unchanged without re-encoding

### Requirement: PNG output option
The system SHALL offer PNG as an optional photo output format and SHALL warn that PNG files are substantially larger than JPG.

#### Scenario: PNG selected
- **WHEN** the user selects PNG and exports a HEIC photo
- **THEN** the output is a valid `.png` and the size estimate reflects the larger size

### Requirement: Color space compatibility
The system SHALL convert wide-gamut (Display P3) images to sRGB when producing JPG/PNG so colors look correct on typical PC displays.

#### Scenario: P3 photo
- **WHEN** a Display P3 photo is converted
- **THEN** the output has an sRGB color profile

### Requirement: Metadata handling
The system SHALL preserve capture date and EXIF metadata in converted photos, and SHALL remove GPS location when the user has disabled location metadata.

#### Scenario: Location disabled
- **WHEN** location metadata is turned off
- **THEN** converted photos contain no GPS tags

#### Scenario: Capture date kept
- **WHEN** a photo is converted
- **THEN** its EXIF capture date matches the original and the zip entry timestamp uses the capture date

### Requirement: Video to MP4 conversion
The system SHALL output videos as `.mp4` with H.264 video and AAC audio by default, remuxing without re-encoding when the source is already H.264/AAC, and transcoding HEVC or other codecs using system encoders.

#### Scenario: HEVC video
- **WHEN** a HEVC `.mov` video is exported with default options
- **THEN** the output is an H.264/AAC `.mp4` that plays on a stock Windows PC

#### Scenario: H.264 source
- **WHEN** the video is already H.264/AAC
- **THEN** it is remuxed to `.mp4` without quality loss

#### Scenario: HDR video
- **WHEN** an HDR (HLG/Dolby Vision) video is converted
- **THEN** it is tone-mapped to SDR so colors are not washed out

### Requirement: Keep original option
The system SHALL allow the user to skip conversion and export original HEIC/HEVC/MOV files.

#### Scenario: Keep originals selected
- **WHEN** keep original is enabled
- **THEN** original resource files are packaged unmodified, except that location metadata is removed when location is turned off (see the `location-privacy` capability of change `harden-privacy-and-delivery`)

### Requirement: Live Photo, RAW and edited assets
The system SHALL export Live Photos as a still image by default (optionally with the paired video as MP4), SHALL export RAW originals as DNG without conversion, and SHALL export the edited (rendered) version of edited assets by default with an option to export the original.

#### Scenario: Live Photo default
- **WHEN** a Live Photo is exported with default options
- **THEN** only the still image is included

#### Scenario: Live Photo with video
- **WHEN** the user enables paired video
- **THEN** both the still and an MP4 with a matching base name are included

#### Scenario: Edited asset
- **WHEN** a photo has user edits
- **THEN** the exported file reflects the edits unless "use original" is selected

### Requirement: Conversion failure isolation
The system MUST treat a conversion failure as that asset's failure, retain the downloaded original for one retry, and continue the batch.

#### Scenario: Corrupt asset
- **WHEN** conversion fails for an asset
- **THEN** the asset is marked failed with a reason and the user may choose to include the original file instead
