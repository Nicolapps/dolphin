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
    "yt-dlp 2026.12.12 https://files.pythonhosted.org/packages/c8/b0/648ddb4e9c0a03af66f85e363f8034def1ca281c48e73118238e00676299/yt_dlp-2026.12.12-py3-none-any.whl 76b13e5485f34841bf10807be1103bb9d8e0551c0aef9aedbfd0e8eb69d9d974"
    # Must be the version the yt-dlp release above pins (`yt-dlp-ejs==` in its metadata).
    "yt-dlp-ejs 0.9.0 https://files.pythonhosted.org/packages/96/5b/283da7401a1450e3da44781dc95c6877ffb66769094e4cccf2a3f5443a66/yt_dlp_ejs-0.9.0-py3-none-any.whl 26645e3c6ef8cf9fe1ecd99fbbc56c4e2571ee00d0e405bf042b8ceeed55659b"
    "certifi 2026.11.20 https://files.pythonhosted.org/packages/6d/39/5eec3296860b94ac20bb8ed807725b88f6adfab3f343df592afd975f5f86/certifi-2026.11.20-py3-none-any.whl 7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f"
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
