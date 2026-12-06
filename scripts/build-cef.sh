#!/bin/zsh
set -euo pipefail
team=${YARDLET_CEF_TEAM:-}
[[ "$team" =~ '^[A-Z0-9]{10}$' ]] ||
    { print -u2 "error: set YARDLET_CEF_TEAM to the ten-character Team ID that signs releases"; exit 1; }
work=${1:?usage: build-cef.sh <work directory> [parallel compiles]}
jobs=${2:-$(/usr/sbin/sysctl -n hw.ncpu)}
mkdir -p "$work"
work=${work:A}
[[ "$work" != *" "* ]] || { print -u2 "error: the work directory's path must not contain spaces"; exit 1; }
command -v git-lfs >/dev/null || { print -u2 "error: git-lfs is not on PATH (brew install git-lfs)"; exit 1; }
xcodebuild -showComponent MetalToolchain 2>/dev/null | grep -q "Status: installed" ||
    { print -u2 "error: Xcode's Metal Toolchain is missing (xcodebuild -downloadComponent MetalToolchain)"; exit 1; }
source "${0:A:h}/heavy-lock.sh" && take_heavy_lock "${0:A}" "$@"

cef_branch=8037
cef_commit=564dd6c4aafff558154bd3176eb5d13551db6734
group=com.zzunkie.webauthn
bundle=${group%.webauthn}
suffix=yardlet

export GN_DEFINES="is_official_build=true proprietary_codecs=true ffmpeg_branding=Chrome symbol_level=1 treat_warnings_as_errors=false branding_file_path=//chrome/app/theme/yardlet/BRANDING"
export GN_OUT_CONFIGS=Release_GN_arm64
export CEF_ARCHIVE_FORMAT=tar.bz2
export DEPOT_TOOLS_METRICS=0
export PATH="$work/depot_tools:$PATH"

if [[ ! -x "$work/depot_tools/python-bin/python3" ]]; then
    [[ -d "$work/depot_tools" ]] ||
        git clone https://chromium.googlesource.com/chromium/tools/depot_tools.git "$work/depot_tools"
    (cd "$work/depot_tools" && ./update_depot_tools)
fi
python="$work/depot_tools/python-bin/python3"
src="$work/chromium_git/chromium/src"
out=out/Release_GN_arm64

if [[ ! -f "$work/.synced" ]]; then
    rm -rf "$work/chromium_git/chromium"
    curl -fsSL -o "$work/automate-git.py" \
        "https://raw.githubusercontent.com/chromiumembedded/cef/$cef_commit/tools/automate/automate-git.py"
    "$python" "$work/automate-git.py" --download-dir="$work/chromium_git" --depot-tools-dir="$work/depot_tools" \
        --branch=$cef_branch --checkout=$cef_commit --no-chromium-history --arm64-build --with-pgo-profiles \
        --no-debug-build --no-build --no-distrib
    touch "$work/.synced"
fi
branding="$src/chrome/app/theme/yardlet/BRANDING"
mkdir -p "${branding:h}"
sed -e "s/^MAC_BUNDLE_ID=.*/MAC_BUNDLE_ID=$bundle/" -e "s/^MAC_TEAM_ID=.*/MAC_TEAM_ID=$team/" \
    "$src/chrome/app/theme/chromium/BRANDING" > "$branding"
grep -qx "MAC_TEAM_ID=$team" "$branding" && grep -qx "MAC_BUNDLE_ID=$bundle" "$branding" ||
    { print -u2 "error: $branding does not name the team and $bundle"; exit 1; }
if [[ ! -f "$work/.generated" ]]; then
    (cd "$src/cef" && "$python" tools/gclient_hook.py)
    touch "$work/.generated"
fi
(cd "$src" && autoninja -j "$jobs" -C "$out" cefclient)
distrib="$src/cef/binary_distrib"
(cd "$src/cef/tools" && "$python" make_distrib.py --output-dir="$distrib" --allow-partial --ninja-build \
    --arm64-build --minimal --no-docs --no-symbols --distrib-subdir-suffix=$suffix)

archives=("$distrib"/cef_binary_*_macosarm64_${suffix}_minimal.tar.bz2(om))
archive=$archives[1]
framework="${archive%.tar.bz2}/Release/Chromium Embedded Framework.framework/Chromium Embedded Framework"
[[ "$("${0:A:h}/cef-webauthn-group.sh" list "$framework")" == "$team.$group"$'\n'"$team.$group-uvk" ]] ||
    { print -u2 "error: the framework's keychain groups are not $team.$group and -uvk"; exit 1; }
print "archive: $archive"
print "CEF_ARCHIVE_SHA256=\"$(/usr/bin/shasum -a 256 "$archive" | cut -d' ' -f1)\""
print "CEF_FRAMEWORK_SHA256=\"$(/usr/bin/shasum -a 256 "$framework" | cut -d' ' -f1)\""
