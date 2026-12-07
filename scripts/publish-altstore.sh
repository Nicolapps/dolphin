#!/usr/bin/env bash
# Publishes a build to AltStore, on GitHub Releases (docs/altstore.md). Run by CI:
#
#     scripts/publish-altstore.sh classic   # ci.yml: the IPA at $IPA_PATH, build $BUILD_NUMBER
#     scripts/publish-altstore.sh pal       # altstore-pal.yml: the ADP unpacked in $ADP_DIR
#
# Each build goes into a release of its own (build-<n> for Classic, altstore-pal-<version>-<build>
# for PAL), and the sources, altstore.json and altstore-pal.json, with the icon, into the
# `altstore` release, whose URLs stay the same from build to build: those are what users add to
# AltStore. Both sources keep their earlier versions (scripts/altstore.py). Needs gh, with GH_TOKEN
# and GH_REPO (owner/name) set.
set -euo pipefail

mode=${1:?usage: publish-altstore.sh classic|pal}
cd "$(dirname "$0")/.."
: "${GH_REPO:?}"
base="https://github.com/$GH_REPO/releases/download"
source_tag=altstore
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Creates a release, unless it exists, without making it the latest.
ensure_release() {
    local tag=$1 title=$2 notes=$3 target=${4:-}
    gh release view "$tag" >/dev/null 2>&1 && return
    gh release create "$tag" --title "$title" --notes "$notes" --latest=false ${target:+--target "$target"}
}

ensure_release "$source_tag" "AltStore sources" \
    "The AltStore sources of Dolphin. Add $base/$source_tag/altstore.json to AltStore, or $base/$source_tag/altstore-pal.json to AltStore PAL. See docs/altstore.md." \
    "$(git rev-parse HEAD)"
cp dolphin/Assets.xcassets/AppIcon.appiconset/icon-1024.png "$work/icon.png"

case "$mode" in
classic)
    : "${IPA_PATH:?}" "${BUILD_NUMBER:?}" "${COMMIT:?}"
    tag="build-$BUILD_NUMBER"
    ensure_release "$tag" "Dolphin build $BUILD_NUMBER ($COMMIT)" \
        "The IPA of build $BUILD_NUMBER, for AltStore Classic." "$(git rev-parse HEAD)"
    gh release upload "$tag" "$IPA_PATH" --clobber
    gh release download "$source_tag" --pattern altstore.json --dir "$work/previous" 2>/dev/null || true
    python3 scripts/altstore.py classic --ipa "$IPA_PATH" \
        --download-url "$base/$tag/$(basename "$IPA_PATH")" --base-url "$base/$source_tag" \
        --previous "$work/previous/altstore.json" --description "$(git log -1 --format=%s)" \
        --out "$work/altstore.json"
    gh release upload "$source_tag" "$work/altstore.json" "$work/icon.png" --clobber
    ;;
pal)
    : "${ADP_DIR:?}" "${MARKETPLACE_ID:?}"
    read -r version build < <(python3 -c 'import json, sys; m = json.load(open(sys.argv[1])); print(m["shortVersionString"], m["bundleVersion"])' "$ADP_DIR/manifest.json")
    tag="altstore-pal-$version-$build"
    ensure_release "$tag" "Dolphin $version ($build) for AltStore PAL" \
        "The package Apple notarized for AltStore PAL, as Apple made it."
    # Flat, as scripts/altstore.py lists them; it checks that no two files share a name.
    python3 scripts/altstore.py pal --adp "$ADP_DIR" --asset-url "$base/$tag" \
        --base-url "$base/$source_tag" --marketplace-id "$MARKETPLACE_ID" \
        --previous "$work/none.json" --out "$work/check.json" >/dev/null
    find "$ADP_DIR" -type f -print0 | xargs -0 gh release upload "$tag" --clobber
    gh release download "$source_tag" --pattern altstore-pal.json --dir "$work/previous" 2>/dev/null || true
    python3 scripts/altstore.py pal --adp "$ADP_DIR" --asset-url "$base/$tag" \
        --base-url "$base/$source_tag" --marketplace-id "$MARKETPLACE_ID" \
        --previous "$work/previous/altstore-pal.json" ${DESCRIPTION:+--description "$DESCRIPTION"} \
        --out "$work/altstore-pal.json"
    gh release upload "$source_tag" "$work/altstore-pal.json" "$work/icon.png" --clobber
    ;;
*)
    echo "usage: publish-altstore.sh classic|pal" >&2
    exit 2
    ;;
esac
