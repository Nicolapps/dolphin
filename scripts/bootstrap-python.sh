#!/usr/bin/env bash
# Downloads what the app embeds to run yt-dlp, into Support/ (ignored by git):
#
# - Support/Python.xcframework: CPython from BeeWare's Python-Apple-support, with the iOS device,
#   iOS simulator and macOS slices merged into one XCFramework for the multiplatform target.
# - Support/app_packages: yt-dlp, its JavaScript challenge solver (yt-dlp-ejs) and certifi
#   (the iOS build of Python has no system CA store to verify HTTPS with). All pure Python.
#
# Every download is pinned and checked against its SHA-256. To update one, change its version and
# hash below; `just bootstrap` then replaces what's in Support/.
#
# Run by `just bootstrap` and by CI. The Xcode build phase that copies all of this into the app
# fails with a pointer here when Support/ is missing or out of date.
set -euo pipefail

PYTHON_VERSION=3.14
PYTHON_SUPPORT_BUILD=b14
PYTHON_IOS_SHA256=703ff822529f46edcbcd8b88096b2544f6990f3109ad38b4b4b61bb489a7c1ee
PYTHON_MACOS_SHA256=4475ee12ea9e4bcba8bc2a74c9ab9c179bb240bb84d46eb4523dbc05c7d00d72

# name version url sha256
PACKAGES=(
    "yt-dlp 2026.11.23 https://files.pythonhosted.org/packages/30/1e/f4bf64ca733135e609696c6df77a6c22c6d4909b6e293e4563ae51ea335c/yt_dlp-2026.11.23-py3-none-any.whl e9188e0c559905f7ee05acc1ba0b6fb3f310e7565bf6dea5f62b5300e0775e35"
    # Must be the version the yt-dlp release above pins (`yt-dlp-ejs==` in its metadata).
    "yt-dlp-ejs 0.8.0 https://files.pythonhosted.org/packages/e3/bd/520769863744b669440a924271a6159ddd82ad5ae26b4ac4d4b69e9f8d44/yt_dlp_ejs-0.8.0-py3-none-any.whl 79300e5fca7f937a1eeede11f0456862c1b41107ce1d726871e0207424f4bdb4"
    "certifi 2026.10.23 https://files.pythonhosted.org/packages/32/d1/a3652fe2c19134d0d15922177821d863cbd7e842d53a21bbe7e8e3a1b5ac/certifi-2026.10.23-py3-none-any.whl e9b54de76e530bb6cf0ccd036787103acb58fd42ba930ea8bf948ddbaa2f61d1"
)

cd "$(dirname "$0")/.."
SUPPORT=Support
STAMP="$SUPPORT/.bootstrap-stamp"

# The stamp is this script's own hash: any change to the pins above redoes the bootstrap.
if command -v shasum >/dev/null; then sha256() { shasum -a 256 "$@"; } else sha256() { sha256sum "$@"; }; fi
wanted_stamp=$(sha256 "$0" | cut -d' ' -f1)
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$wanted_stamp" ] && [ "${1:-}" != "--force" ]; then
    echo "Support/ is up to date."
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

download() { # url sha256 destination
    echo "Downloading $1"
    curl --fail --location --silent --show-error --retry 3 -o "$3" "$1"
    echo "$2  $3" | sha256 -c - >/dev/null || { echo "error: checksum mismatch for $1" >&2; exit 1; }
}

rm -rf "$SUPPORT/Python.xcframework" "$SUPPORT/app_packages" "$STAMP"
mkdir -p "$SUPPORT/app_packages"

# Python
base="https://github.com/beeware/Python-Apple-support/releases/download/$PYTHON_VERSION-$PYTHON_SUPPORT_BUILD"
download "$base/Python-$PYTHON_VERSION-iOS-support.$PYTHON_SUPPORT_BUILD.tar.gz" "$PYTHON_IOS_SHA256" "$work/ios.tar.gz"
download "$base/Python-$PYTHON_VERSION-macOS-support.$PYTHON_SUPPORT_BUILD.tar.gz" "$PYTHON_MACOS_SHA256" "$work/macos.tar.gz"
mkdir -p "$work/ios" "$work/macos"
tar -xzf "$work/ios.tar.gz" -C "$work/ios"
tar -xzf "$work/macos.tar.gz" -C "$work/macos"

# The iOS XCFramework is the base: besides its slices, it has the shared standard library (lib/)
# and the helpers the build phase uses (build/). Add the macOS slice to it, and to its Info.plist.
mv "$work/ios/Python.xcframework" "$work/Python.xcframework"
cp -R "$work/macos/Python.xcframework/macos-arm64_x86_64" "$work/Python.xcframework/"
python3 - "$work/Python.xcframework/Info.plist" "$work/macos/Python.xcframework/Info.plist" <<'EOF'
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    merged = plistlib.load(f)
with open(sys.argv[2], 'rb') as f:
    macos = plistlib.load(f)
merged['AvailableLibraries'] += macos['AvailableLibraries']
with open(sys.argv[1], 'wb') as f:
    plistlib.dump(merged, f)
EOF
mv "$work/Python.xcframework" "$SUPPORT/Python.xcframework"
{ cat "$work/ios/VERSIONS"; echo; cat "$work/macos/VERSIONS"; } > "$SUPPORT/Python.xcframework/VERSIONS"

# Packages: pure-Python wheels, so installing one is unzipping it.
for package in "${PACKAGES[@]}"; do
    read -r name version url hash <<<"$package"
    wheel="$work/$(basename "$url")"
    download "$url" "$hash" "$wheel"
    unzip -q -o "$wheel" -d "$SUPPORT/app_packages"
    echo "Installed $name $version"
done
# Wheel metadata and data files (yt-dlp's man page and shell completions) aren't needed at runtime.
rm -rf "$SUPPORT"/app_packages/*.data

echo "$wanted_stamp" > "$STAMP"
echo "Support/ is ready."
