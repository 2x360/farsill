#!/usr/bin/env bash
set -euo pipefail
app=${1:?Provide the built Farsill.app directory}
out=${2:?Provide the artifact directory}
mkdir -p "$out"
out=$(cd "$out" && pwd)
stage=$(mktemp -d "${TMPDIR:-/tmp}/farsill.XXXXXXXX")
test -x "$app/Farsill"
test -s "$app/Lake.jpg"
test -s "$app/Assets.car"
python3 - "$app/Info.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as file:
    info = plistlib.load(file)
if info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
    sys.exit("Expected a physical iPhone build")
for key in ("NSCameraUsageDescription", "NSPhotoLibraryAddUsageDescription", "CFBundleIdentifier"):
    if not info.get(key):
        sys.exit(f"Missing {key}")
PY
mkdir "$stage/Payload"
cp -R "$app" "$stage/Payload/Farsill.app"
cd "$stage"
zip -qry Farsill-unsigned.ipa Payload
unzip -tq Farsill-unsigned.ipa
mv Farsill-unsigned.ipa "$out/"
