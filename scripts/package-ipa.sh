#!/usr/bin/env bash
# Packages an unsigned iOS archive as an IPA for AltStore Classic (docs/altstore.md):
#
#     scripts/package-ipa.sh build/dolphin-iOS.xcarchive build/Dolphin.ipa
#
# AltStore signs the app again on the device, with the user's own Apple ID, so the IPA only needs
# an ad hoc signature (no certificate). What it needs from the signature is the entitlements: it
# registers the app group they name with the user's Apple ID, and puts it in the provisioning
# profile. So the frameworks are signed without entitlements, then the share extension and the
# app with their entitlements files, from the inside out, as CI's TestFlight job does.
set -euo pipefail

archive=${1:?usage: package-ipa.sh <archive> <ipa>}
ipa=${2:?usage: package-ipa.sh <archive> <ipa>}
cd "$(dirname "$0")/.."

app_name=Dolphin.app
group=group.dev.ettlin.nicolas.dolphin
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/Payload"
ditto "$archive/Products/Applications/$app_name" "$work/Payload/$app_name"
app="$work/Payload/$app_name"

for framework in "$app"/Frameworks/*.framework; do
    codesign --force --sign - "$framework"
done
codesign --force --sign - --entitlements ShareExtension/ShareExtension-iOS.entitlements \
    "$app/PlugIns/DolphinShare.appex"
codesign --force --sign - --entitlements dolphin/dolphin-iOS.entitlements "$app"
codesign -d --entitlements - "$app/PlugIns/DolphinShare.appex" 2>/dev/null | grep -qF "$group"
codesign -d --entitlements - "$app" 2>/dev/null | grep -qF "$group"

mkdir -p "$(dirname "$ipa")"
ipa=$(cd "$(dirname "$ipa")" && pwd)/$(basename "$ipa")
rm -f "$ipa"
(cd "$work" && zip -qry "$ipa" Payload)
echo "Packaged $ipa ($(du -h "$ipa" | cut -f1))"
