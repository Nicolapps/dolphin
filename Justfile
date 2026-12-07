project := "dolphin.xcodeproj"
scheme := "dolphin"
derived := "build"
# The build number is the commit count, which only goes up, as App Store Connect requires.
# `git rev-list --reverse HEAD | sed -n <n>p` turns a build number back into its commit.
build_number := `git rev-list --count HEAD`
commit := `git rev-parse --short HEAD`

# List available recipes
default:
    @just --list

# Download Python and yt-dlp into Support/ (pinned versions; see the script)
bootstrap *args:
    scripts/bootstrap-python.sh {{args}}

# Build the Mac app (config: Debug or Release)
build config="Debug": bootstrap
    xcodebuild -project "{{project}}" -scheme "{{scheme}}" -configuration {{config}} \
        -destination "platform=macOS" -derivedDataPath {{derived}} -quiet \
        CURRENT_PROJECT_VERSION={{build_number}} GIT_COMMIT={{commit}} build

# Build the iOS app for the simulator (config: Debug or Release)
build-ios config="Debug": bootstrap
    xcodebuild -project "{{project}}" -scheme "{{scheme}}" -configuration {{config}} \
        -destination "generic/platform=iOS Simulator" -derivedDataPath {{derived}} -quiet \
        CURRENT_PROJECT_VERSION={{build_number}} GIT_COMMIT={{commit}} build

# Run the Python bridge's tests against the pinned yt-dlp (arguments go to unittest, e.g. -k SubRip)
test *args:
    scripts/test-python.sh {{args}}

# Pin the latest yt-dlp, its yt-dlp-ejs and certifi in scripts/bootstrap-python.sh
update-yt-dlp *args:
    scripts/update-yt-dlp.py {{args}}

# Build, then launch the Mac app
run config="Debug": (build config)
    open "{{derived}}/Build/Products/{{config}}/Dolphin.app"

# Archive a Release build of the Mac app at the current commit and upload it to App Store Connect
upload: bootstrap
    @git diff --quiet HEAD || { echo "Commit your changes first: the build number is the commit count"; exit 1; }
    rm -rf {{derived}}/dolphin-macOS.xcarchive {{derived}}/export-macos
    xcodebuild -project "{{project}}" -scheme "{{scheme}}" -configuration Release \
        -destination "generic/platform=macOS" -derivedDataPath {{derived}} \
        -archivePath {{derived}}/dolphin-macOS.xcarchive -allowProvisioningUpdates -quiet \
        CURRENT_PROJECT_VERSION={{build_number}} GIT_COMMIT={{commit}} archive
    xcodebuild -exportArchive -archivePath {{derived}}/dolphin-macOS.xcarchive \
        -exportOptionsPlist scripts/ExportOptions.plist -exportPath {{derived}}/export-macos \
        -allowProvisioningUpdates
    @echo "Uploaded macOS build {{build_number}} ({{commit}})"

# Archive a Release build of the iOS app at the current commit and upload it to App Store Connect
upload-ios: bootstrap
    @git diff --quiet HEAD || { echo "Commit your changes first: the build number is the commit count"; exit 1; }
    rm -rf {{derived}}/dolphin-iOS.xcarchive {{derived}}/export-ios
    xcodebuild -project "{{project}}" -scheme "{{scheme}}" -configuration Release \
        -destination "generic/platform=iOS" -derivedDataPath {{derived}} \
        -archivePath {{derived}}/dolphin-iOS.xcarchive -allowProvisioningUpdates -quiet \
        CURRENT_PROJECT_VERSION={{build_number}} GIT_COMMIT={{commit}} archive
    xcodebuild -exportArchive -archivePath {{derived}}/dolphin-iOS.xcarchive \
        -exportOptionsPlist scripts/ExportOptions.plist -exportPath {{derived}}/export-ios \
        -allowProvisioningUpdates
    @echo "Uploaded iOS build {{build_number}} ({{commit}})"

# Build an IPA for AltStore Classic, signed ad hoc, at build/Dolphin.ipa (see docs/altstore.md)
ipa: bootstrap
    rm -rf {{derived}}/dolphin-AltStore.xcarchive
    xcodebuild -project "{{project}}" -scheme "{{scheme}}" -configuration Release \
        -destination "generic/platform=iOS" -derivedDataPath {{derived}} \
        -archivePath {{derived}}/dolphin-AltStore.xcarchive -quiet CODE_SIGNING_ALLOWED=NO \
        CURRENT_PROJECT_VERSION={{build_number}} GIT_COMMIT={{commit}} archive
    scripts/package-ipa.sh {{derived}}/dolphin-AltStore.xcarchive {{derived}}/Dolphin.ipa

# Upload the App Store Connect API key so CI uploads the iOS and Mac apps to TestFlight
setup-testflight:
    scripts/setup-testflight-secrets.sh

# Remove build output
clean:
    rm -rf {{derived}}
