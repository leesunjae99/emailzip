## ADDED Requirements

### Requirement: Location removal applies to every exported photo
When the user has disabled "Include location", the system MUST ensure no exported photo contains GPS location metadata, regardless of the selected photo format, including *Keep original* and RAW/DNG files.

#### Scenario: Keep original HEIC with location off
- **WHEN** photo format is Keep original, "Include location" is off, and the source HEIC has GPS tags
- **THEN** the exported file is still a HEIC, keeps its dimensions, orientation and capture date, and contains no GPS tags

#### Scenario: Keep original PNG and JPEG with location off
- **WHEN** photo format is Keep original, "Include location" is off, and the source is a PNG or JPEG with GPS tags
- **THEN** the exported file has the same type, keeps its capture date, and contains no GPS tags

#### Scenario: RAW photo without GPS
- **WHEN** "Include location" is off and a RAW/DNG file has no GPS tags
- **THEN** the file is copied unchanged

#### Scenario: RAW photo with GPS and location off
- **WHEN** "Include location" is off and a RAW/DNG file has GPS tags
- **THEN** the asset fails closed as described in "Fail closed when location cannot be removed"

#### Scenario: Location on keeps the original bytes
- **WHEN** photo format is Keep original and "Include location" is on
- **THEN** the exported file is a byte-for-byte copy of the original

### Requirement: Location removal applies to every exported video
When the user has disabled "Include location", the system MUST ensure no exported video, including the paired video of a Live Photo, contains location metadata, whether the video is converted to MP4 or kept as the original format.

#### Scenario: MP4 conversion with location off
- **WHEN** a video with location metadata is exported as MP4 with "Include location" off
- **THEN** the output contains no location metadata items

#### Scenario: Keep original video with location off
- **WHEN** a video with location metadata is exported with Keep original and "Include location" off
- **THEN** the output keeps the QuickTime container and contains no location metadata items

#### Scenario: H.264 remux stays lossless
- **WHEN** an H.264/AAC video is exported with "Include location" off
- **THEN** the video and audio are not re-encoded

#### Scenario: Location on leaves video metadata alone
- **WHEN** "Include location" is on
- **THEN** video metadata is not filtered

### Requirement: Fail closed when location cannot be removed
If the user has disabled "Include location" and the system cannot guarantee that location metadata was removed from an asset, it MUST NOT export that asset's file unmodified. It MUST mark the asset as failed with a reason that explains the cause and continue with the remaining assets.

#### Scenario: Unsupported file
- **WHEN** "Include location" is off and a photo's format cannot be rewritten without GPS
- **THEN** the asset is marked failed with a reason that mentions location, no file is added to the zip for it, and the batch continues

### Requirement: Keep original is unmodified except for location
The system SHALL package original files without any change when "Keep original" is selected and "Include location" is on. When "Include location" is off, Keep original SHALL keep the file type, dimensions, orientation and capture date and SHALL remove only location metadata; HEIC, JPEG and PNG files MAY be re-encoded at maximum quality because the system image framework cannot remove location from them in place.

#### Scenario: Visible content preserved
- **WHEN** a Keep original photo is exported with location off
- **THEN** its type, dimensions, orientation and EXIF capture date equal the source's
