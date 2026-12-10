#!/bin/zsh
# Last modified: 2026-12-10--0714
# Wrap the dev-signed fooplayer iOS build (.app) as an .ipa for the over-the-air install page
# (tools/ios_ota_publish.py runs this on the M4 over ssh). Adapted from duo-browser/tools/ota-package.sh.
# Usage: ios-ota-package.sh <Runner.app> <out.ipa>
set -e
app="$1"; out="$2"
[[ -d "$app" && -n "$out" ]] || { echo "usage: ios-ota-package.sh <Runner.app> <out.ipa>"; exit 2; }
tmp=~/builds/fooplayer-ota-tmp.noindex
/usr/bin/python3 -c 'import shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$tmp"
mkdir -p "$tmp/Payload" "${out:h}"
ditto "$app" "$tmp/Payload/Runner.app"
codesign --verify --deep --strict "$tmp/Payload/Runner.app"
# the development profile must list the owner's Duo, or iOS refuses the install
security cms -D -i "$tmp/Payload/Runner.app/embedded.mobileprovision" 2>/dev/null | grep -q 00008160-000809CC36C0000A \
  || { echo "the profile doesn't list the Duo (00008160-000809CC36C0000A)"; exit 3; }
/usr/bin/python3 -c 'import os,sys; os.path.exists(sys.argv[1]) and os.remove(sys.argv[1])' "$out"
ditto -c -k --norsrc --keepParent "$tmp/Payload" "$out"
/usr/bin/python3 -c 'import shutil,sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$tmp"
ls -l "$out"
