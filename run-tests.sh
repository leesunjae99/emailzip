#!/bin/bash

# Exit on any error
set -e

# Color codes
GREEN='\033[0;32m'
BLUE='\033[0;34m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo -e "${BLUE}=== Starting EmailZip Local Test Run ===${NC}"

# 1. Regenerate Xcode Project
echo -e "\n${BLUE}[1/3] Regenerating Xcode project with XcodeGen...${NC}"
xcodegen generate

# 2. Run ExportCore SPM tests
echo -e "\n${BLUE}[2/3] Running ExportCore unit tests...${NC}"
cd Packages/ExportCore
swift test

# 3. Compile main Xcode project target to ensure no integration issues
echo -e "\n${BLUE}[3/3] Building main app target (EmailZip) for simulator...${NC}"
cd ../..
xcodebuild build -scheme EmailZip -sdk iphonesimulator -quiet

echo -e "\n${GREEN}✔ All steps and tests completed successfully!${NC}"
