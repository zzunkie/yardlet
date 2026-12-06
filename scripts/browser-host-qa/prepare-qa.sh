#!/bin/zsh
set -euo pipefail
source_app=$1
destination=$2
identifier=$3
signing_identity=${YARDLET_SIGNING_IDENTITY:--}
profile=${YARDLET_PROVISIONING_PROFILE:-}
[[ -z "$profile" || "$signing_identity" != "-" ]] || {
    echo "error: YARDLET_PROVISIONING_PROFILE needs YARDLET_SIGNING_IDENTITY" >&2; exit 1; }
[[ "$destination" == */browser-host-qa/* ]] || { echo "destination must be under a browser-host-qa directory" >&2; exit 2; }
rm -rf "$destination"
mkdir -p "${destination:h}"
/usr/bin/ditto "$source_app" "$destination"

rename_and_sign() {
    local bundle=$1 plist="$1/Contents/Info.plist"
    local current=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$plist")
    local renamed=${current/#com.zzunkie.yardlet/$identifier}
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $renamed" "$plist"
    [[ "$signing_identity" == "-" ]] || return 0
    /usr/bin/codesign --force --sign - --requirements "=designated => identifier \"$renamed\"" "$bundle" >/dev/null 2>&1
}

host="$destination/Contents/Frameworks/Yardlet Browser Host.app"
if [[ -d "$host" ]]; then
    for helper in "$host"/Contents/Frameworks/*.app(N); do rename_and_sign "$helper"; done
    [[ -n "$profile" ]] || rename_and_sign "$host"
fi
for helper in "$destination"/Contents/Helpers/*.app(N); do rename_and_sign "$helper"; done
/usr/libexec/PlistBuddy -c "Set :CFBundleName ${destination:t:r}" "$destination/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName ${destination:t:r}" "$destination/Contents/Info.plist"
for key in SUFeedURL SUPublicEDKey; do
    /usr/libexec/PlistBuddy -c "Delete :$key" "$destination/Contents/Info.plist" 2>/dev/null || true
done
rename_and_sign "$destination"
if [[ "$signing_identity" != "-" ]]; then
    "${0:A:h:h}/sign-app.sh" "$destination"
fi
/usr/bin/codesign --verify --deep --strict "$destination"
echo "$destination"
