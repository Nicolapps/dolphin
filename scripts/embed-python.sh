#!/usr/bin/env bash
# shellcheck disable=SC2153 # ARCHS and the other uppercase variables come from Xcode
# Xcode build phase: puts Python, yt-dlp and the app's Python code into the app bundle.
#
#   <resources>/app            the app's own Python code (python/ in the repository)
#   <resources>/app_packages   yt-dlp and the other packages (Support/app_packages)
#
# and the standard library, which is laid out differently on each platform:
#
# - iOS: an iOS app can only load code from frameworks, so the standard library goes in
#   <app>/python/lib, and each of its binary modules (.so) moves into a framework of its own in
#   <app>/Frameworks. A .fwork file left where the module was tells Python where to find it. This
#   is what Python's own iOS support expects (PEP 730), and follows
#   Support/Python.xcframework/build/utils.sh, which ships with the framework.
# - macOS: the standard library stays inside the embedded Python.framework. Its binary modules
#   are signed here with the app's identity, as the hardened runtime only loads libraries signed
#   by the same team; then the framework is signed again around them.
#
# Runs after "Embed Frameworks". Needs ENABLE_USER_SCRIPT_SANDBOXING = NO, as it reads Support/
# and writes into the bundle.
set -euo pipefail

SUPPORT="$PROJECT_DIR/Support"
XCFRAMEWORK="$SUPPORT/Python.xcframework"
PYTHON_VER=python3.14

wanted_stamp=$(shasum -a 256 "$PROJECT_DIR/scripts/bootstrap-python.sh" | cut -d' ' -f1)
if [ "$(cat "$SUPPORT/.bootstrap-stamp" 2>/dev/null)" != "$wanted_stamp" ]; then
    echo "error: Support/ is missing or out of date. Run \`just bootstrap\` (scripts/bootstrap-python.sh), then build again."
    exit 1
fi

RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
FRAMEWORKS="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"

# Signing is off for unsigned CI builds; the export signs the app later.
SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-}"
if [ "${CODE_SIGNING_ALLOWED:-YES}" != "YES" ]; then
    SIGN_IDENTITY=""
fi
sign() {
    if [ -n "$SIGN_IDENTITY" ]; then
        # shellcheck disable=SC2086 # OTHER_CODE_SIGN_FLAGS holds several flags
        /usr/bin/codesign --force --sign "$SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} -o runtime --timestamp=none \
            --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$@"
    fi
}

echo "Installing the app's Python code and packages"
mkdir -p "$RESOURCES"
rsync -a --delete --exclude '__pycache__' "$PROJECT_DIR/python/" "$RESOURCES/app/"
rsync -a --delete --exclude '__pycache__' "$SUPPORT/app_packages/" "$RESOURCES/app_packages/"

# Parts of the standard library the app never uses: the test suite alone is 38 MB.
STDLIB_EXCLUDES=(--exclude 'test/' --exclude 'idlelib/' --exclude 'tkinter/' --exclude 'turtledemo/'
    --exclude 'turtle.py' --exclude 'ensurepip/' --exclude '__pycache__' --exclude '*.a'
    --exclude 'pkgconfig/' --exclude 'config-3.*/')

case "$PLATFORM_NAME" in
iphoneos | iphonesimulator)
    if [ "$PLATFORM_NAME" = iphonesimulator ]; then slice=ios-arm64_x86_64-simulator; else slice=ios-arm64; fi
    lib="$CODESIGNING_FOLDER_PATH/python/lib"
    echo "Installing the Python standard library for $PLATFORM_NAME ($ARCHS)"
    mkdir -p "$lib"
    rsync -a --delete "${STDLIB_EXCLUDES[@]}" --exclude 'libpython*.dylib' "$XCFRAMEWORK/lib/" "$lib/"

    # The architecture-specific part: the binary modules and sysconfig data. A build for several
    # architectures (a generic simulator build: arm64 and x86_64) needs fat binary modules.
    read -r -a archs <<<"$ARCHS"
    rsync -a "${STDLIB_EXCLUDES[@]}" --exclude 'libpython*.dylib' "$XCFRAMEWORK/$slice/lib-${archs[0]}/" "$lib/"
    for arch in "${archs[@]:1}"; do
        arch_lib="$XCFRAMEWORK/$slice/lib-$arch"
        rsync -a "${STDLIB_EXCLUDES[@]}" --exclude '*.so' --exclude 'libpython*.dylib' "$arch_lib/" "$lib/"
        (cd "$arch_lib" && find . -name '*.so') | while read -r so; do
            lipo -create "$lib/$so" "$arch_lib/$so" -output "$lib/$so"
        done
    done

    # Move each binary module into a framework, as in utils.sh's install_dylib.
    dynload="$lib/$PYTHON_VER/lib-dynload"
    mkdir -p "$FRAMEWORKS"
    # Frameworks left from a previous build of this phase, whose modules are now .fwork files.
    find "$FRAMEWORKS" -mindepth 2 -maxdepth 2 -name '*.origin' -path '*.framework/*' -print0 | while IFS= read -r -d '' origin; do
        rm -rf "$(dirname "$origin")"
    done
    find "$dynload" -name '*.so' | while read -r so; do
        module=$(basename "$so" | cut -d. -f1)
        framework="$FRAMEWORKS/$module.framework"
        mkdir -p "$framework"
        cp "$XCFRAMEWORK/build/iOS-dylib-Info-template.plist" "$framework/Info.plist"
        plutil -replace CFBundleExecutable -string "$module" "$framework/Info.plist"
        plutil -replace CFBundleIdentifier -string "$(echo "$PRODUCT_BUNDLE_IDENTIFIER.$module" | tr _ -)" "$framework/Info.plist"
        plutil -replace MinimumOSVersion -string "$IPHONEOS_DEPLOYMENT_TARGET" "$framework/Info.plist"
        mv "$so" "$framework/$module"
        echo "Frameworks/$module.framework/$module" >"${so%.so}.fwork"
        relative="${so#"$CODESIGNING_FOLDER_PATH/"}"
        echo "${relative%.so}.fwork" >"$framework/$module.origin"
        # The modules that link OpenSSL need a privacy manifest of their own: see the file.
        case "$module" in
        _ssl | _hashlib) cp "$PROJECT_DIR/scripts/OpenSSL-PrivacyInfo.xcprivacy" "$framework/PrivacyInfo.xcprivacy" ;;
        esac
        sign "$framework"
    done
    echo "Moved $(find "$dynload" -name '*.fwork' | wc -l | tr -d ' ') binary modules into frameworks"
    ;;
macosx)
    framework="$FRAMEWORKS/Python.framework"
    version_dir="$framework/Versions/3.14"
    if [ ! -d "$version_dir/lib/$PYTHON_VER" ]; then
        echo "error: $version_dir/lib/$PYTHON_VER is missing: is Python.xcframework embedded before this phase?"
        exit 1
    fi
    echo "Trimming the Python framework"
    # Resources/Python.app is the interpreter as a standalone app, which the app doesn't use. It
    # must go: the Mac App Store rejects an app containing an executable without the App Sandbox
    # entitlement. So must the command-line interpreters in bin/.
    rm -rf "${version_dir:?}/bin" "${version_dir:?}/include" "${version_dir:?}/lib/pkgconfig" \
        "${version_dir:?}/Resources/Python.app"
    for excluded in test idlelib tkinter turtledemo turtle.py ensurepip; do
        rm -rf "${version_dir:?}/lib/$PYTHON_VER/$excluded"
    done
    find "$version_dir/lib" \( -name '*.a' -o -name '__pycache__' -o -name 'config-3.*' \) -prune -exec rm -rf {} +

    if [ -n "$SIGN_IDENTITY" ]; then
        echo "Signing the Python binary modules"
        find "$version_dir/lib" \( -name '*.so' -o -name '*.dylib' \) -type f -print0 | while IFS= read -r -d '' binary; do
            sign "$binary"
        done
        sign "$framework"
    fi
    ;;
*)
    echo "error: unsupported platform $PLATFORM_NAME"
    exit 1
    ;;
esac
