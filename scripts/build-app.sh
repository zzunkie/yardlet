#!/bin/zsh

set -euo pipefail
source "${0:A:h}/heavy-lock.sh" && take_heavy_lock "${0:A}" "$@"

PROJECT_ROOT=${0:A:h:h}
CONFIGURATION=${1:-debug}
BUILD_SYSTEM=${YARDLET_BUILD_SYSTEM:-native}
APP_DIR="$PROJECT_ROOT/.build/Yardlet.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_WORK_DIR="$PROJECT_ROOT/.build/YardletIconAssets"
ICON_SET_DIR="$ICON_WORK_DIR/AppIcon.iconset"
MACOS_ICON="$ICON_WORK_DIR/AppIcon-1024.png"

FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"

ARCHS=(${=YARDLET_ARCHS:-})

CEF_VERSION="154.0.28+g564dd6c+chromium-154.0.8037.58"
CEF_CACHE="$HOME/Library/Caches/Yardlet/CEF"
CEF_DIR=""
if [[ "${YARDLET_WITHOUT_CEF:-}" == 1 ]]; then
    if [[ "$CONFIGURATION" == release ]]; then
        echo "error: release bundles always include CEF; unset YARDLET_WITHOUT_CEF" >&2
        exit 1
    fi
else
    if (( ${#ARCHS} > 1 )); then
        echo "error: a bundle with CEF has one architecture; build a universal bundle with YARDLET_WITHOUT_CEF=1" >&2
        exit 1
    fi
    case ${ARCHS[1]:-$(/usr/bin/uname -m)} in
        arm64)
            CEF_NAME="cef_binary_${CEF_VERSION}_macosarm64_yardlet_minimal"
            CEF_ARCHIVE_URL="https://github.com/zzunkie/yardlet/releases/download/cef-154.0.28-yardlet/cef_binary_154.0.28%2Bg564dd6c%2Bchromium-154.0.8037.58_macosarm64_yardlet_minimal.tar.bz2"
            CEF_ARCHIVE_SHA256="e5934e060d50c548e8a19247215f047a6d8cbe15414d61ecc4b7c3e74692fae3"
            CEF_FRAMEWORK_SHA256="5b5913af6eb22b43c1c6ab4f7f7467a1a775fa4a2e7d99c6a4337bc7b122c994"
            ;;
        x86_64)
            CEF_NAME="cef_binary_${CEF_VERSION}_macosx64_minimal"
            CEF_ARCHIVE_URL="https://cef-builds.spotifycdn.com/cef_binary_154.0.28%2Bg564dd6c%2Bchromium-154.0.8037.58_macosx64_minimal.tar.bz2"
            CEF_ARCHIVE_SHA256="0a4269342ed049ad571133eae93f90466cae6fea881872a3383c991c2945da11"
            CEF_FRAMEWORK_SHA256="94026293641d1dfabccfb33d9cb35cf3bb263f73c7dd8620f8548a2c17843bad"
            ;;
        *)
            echo "error: no CEF build is pinned for ${ARCHS[1]:-$(/usr/bin/uname -m)}" >&2
            exit 1
            ;;
    esac
    CEF_DIR="$CEF_CACHE/$CEF_NAME"
    CEF_ARCHIVE="$CEF_CACHE/$CEF_NAME.tar.bz2"
    CEF_BINARY="$CEF_DIR/Release/Chromium Embedded Framework.framework/Chromium Embedded Framework"
    if [[ ! -f "$CEF_BINARY" && ! -f "$CEF_ARCHIVE" && "${YARDLET_DOWNLOAD_CEF:-}" == 1 ]]; then
        mkdir -p "$CEF_CACHE"
        /usr/bin/curl -fL --retry 3 -o "$CEF_ARCHIVE.partial" "$CEF_ARCHIVE_URL"
        /bin/mv "$CEF_ARCHIVE.partial" "$CEF_ARCHIVE"
    fi
    if [[ ! -f "$CEF_BINARY" && -f "$CEF_ARCHIVE" ]]; then
        if [[ "$(/usr/bin/shasum -a 256 "$CEF_ARCHIVE" | cut -d' ' -f1)" != "$CEF_ARCHIVE_SHA256" ]]; then
            echo "error: $CEF_ARCHIVE does not match the pinned SHA-256 $CEF_ARCHIVE_SHA256" >&2
            exit 1
        fi
        /usr/bin/tar -xjf "$CEF_ARCHIVE" -C "$CEF_CACHE"
    fi
    if [[ ! -f "$CEF_BINARY" ]]; then
        cat >&2 <<EOF
error: CEF $CEF_VERSION is not in $CEF_CACHE.
Download and verify the pinned build, then run this script again:
  mkdir -p "$CEF_CACHE" && cd "$CEF_CACHE"
  curl -fL -o "$CEF_NAME.tar.bz2" "$CEF_ARCHIVE_URL"
  echo "$CEF_ARCHIVE_SHA256  $CEF_NAME.tar.bz2" | shasum -a 256 -c -
EOF
        exit 1
    fi
    if [[ "$(/usr/bin/shasum -a 256 "$CEF_BINARY" | cut -d' ' -f1)" != "$CEF_FRAMEWORK_SHA256" ]]; then
        echo "error: $CEF_BINARY does not match the pinned CEF build; remove $CEF_DIR and extract the archive again" >&2
        exit 1
    fi
fi
export YARDLET_CEF_DIR="$CEF_DIR"

SCRCPY_SERVER_URL="https://github.com/Genymobile/scrcpy/releases/download/v5.0.1/scrcpy-server-v5.0.1"
SCRCPY_SERVER_SHA256="764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536"
SCRCPY_SERVER="$HOME/Library/Caches/Yardlet/scrcpy/${SCRCPY_SERVER_URL:t}"
if [[ ! -f "$SCRCPY_SERVER" ]]; then
    mkdir -p "${SCRCPY_SERVER:h}"
    /usr/bin/curl -fL --retry 3 -o "$SCRCPY_SERVER.partial" "$SCRCPY_SERVER_URL"
    /bin/mv "$SCRCPY_SERVER.partial" "$SCRCPY_SERVER"
fi
if [[ "$(/usr/bin/shasum -a 256 "$SCRCPY_SERVER" | cut -d' ' -f1)" != "$SCRCPY_SERVER_SHA256" ]]; then
    echo "error: $SCRCPY_SERVER does not match the pinned SHA-256 $SCRCPY_SERVER_SHA256; remove it and run this script again" >&2
    exit 1
fi

cd "$PROJECT_ROOT"
swift_build() {
    if (( ${#ARCHS} == 0 )); then
        swift build --build-system "$BUILD_SYSTEM" -c "$CONFIGURATION" "$@"
        return
    fi
    local arch
    for arch in $ARCHS; do
        swift build --build-system "$BUILD_SYSTEM" -c "$CONFIGURATION" --arch "$arch" "$@"
    done
}
swift_build --product NativeHarnessClient
swift_build --product yardlet-mcp
swift_build --product yardlet-lid-helper
swift_build --product YardletSimulatorHost
swift_build --product YardletAgentHost
swift_build --product YardletComputerUse
if [[ -n "$CEF_DIR" ]]; then
    swift_build --product YardletCEFHelper
    swift_build --product YardletBrowserHost
fi
BIN_DIRS=("${(@f)$(swift_build --show-bin-path)}")
BIN_DIR=$BIN_DIRS[1]
install_executable() {
    local name=$1 destination=$2
    if (( ${#BIN_DIRS} > 1 )); then
        /usr/bin/lipo -create -output "$destination" "${^BIN_DIRS[@]}/$name"
    else
        cp "$BIN_DIR/$name" "$destination"
    fi
    chmod 755 "$destination"
}

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$PROJECT_ROOT/Packaging/Info.plist" "$CONTENTS_DIR/Info.plist"
if SOURCE_COMMIT=$(git -C "$PROJECT_ROOT" rev-parse --short=8 HEAD 2>/dev/null); then
    [[ -z "$(git -C "$PROJECT_ROOT" status --porcelain --untracked-files=no 2>/dev/null)" ]] || SOURCE_COMMIT+="-dirty"
    /usr/libexec/PlistBuddy -c "Add :YardletSourceCommit string $SOURCE_COMMIT" "$CONTENTS_DIR/Info.plist"
fi

GOOGLE_CLIENT_FILE="$PROJECT_ROOT/Packaging/GoogleOAuthClient.json"
GOOGLE_CLIENT_ID=${YARDLET_GOOGLE_CLIENT_ID:-}
GOOGLE_CLIENT_SECRET=${YARDLET_GOOGLE_CLIENT_SECRET:-}
if [[ -z "$GOOGLE_CLIENT_ID" && -f "$GOOGLE_CLIENT_FILE" ]]; then
    google_client_value() {
        /usr/bin/plutil -extract "installed.$1" raw -o - "$GOOGLE_CLIENT_FILE" 2>/dev/null \
            || /usr/bin/plutil -extract "$1" raw -o - "$GOOGLE_CLIENT_FILE" 2>/dev/null \
            || true
    }
    GOOGLE_CLIENT_ID=$(google_client_value client_id)
    GOOGLE_CLIENT_SECRET=$(google_client_value client_secret)
fi
if [[ -n "$GOOGLE_CLIENT_ID" ]]; then
    /usr/libexec/PlistBuddy -c "Add :YardletGoogleOAuthClientID string $GOOGLE_CLIENT_ID" "$CONTENTS_DIR/Info.plist"
    if [[ -n "$GOOGLE_CLIENT_SECRET" ]]; then
        /usr/libexec/PlistBuddy -c "Add :YardletGoogleOAuthClientSecret string $GOOGLE_CLIENT_SECRET" "$CONTENTS_DIR/Info.plist"
        echo "Google OAuth app: built in" >&2
    else
        echo "warning: Google OAuth app built in without its client secret; sign-in will fail" >&2
    fi
else
    echo "Google OAuth app: none built in (Packaging/GoogleOAuthClient.json is absent)" >&2
fi
unset GOOGLE_CLIENT_SECRET

MICROSOFT_CLIENT_FILE="$PROJECT_ROOT/Packaging/MicrosoftOAuthClient.json"
MICROSOFT_CLIENT_ID=${YARDLET_MICROSOFT_CLIENT_ID:-}
if [[ -z "$MICROSOFT_CLIENT_ID" && -f "$MICROSOFT_CLIENT_FILE" ]]; then
    MICROSOFT_CLIENT_ID=$(/usr/bin/plutil -extract client_id raw -o - "$MICROSOFT_CLIENT_FILE" 2>/dev/null || true)
fi
if [[ -n "$MICROSOFT_CLIENT_ID" ]]; then
    /usr/libexec/PlistBuddy -c "Add :YardletMicrosoftOAuthClientID string $MICROSOFT_CLIENT_ID" "$CONTENTS_DIR/Info.plist"
    echo "Microsoft app: built in" >&2
else
    echo "Microsoft app: none built in (Packaging/MicrosoftOAuthClient.json is absent)" >&2
fi

SPARKLE_FEED_URL=${YARDLET_SPARKLE_FEED_URL:-}
SPARKLE_PUBLIC_KEY=${YARDLET_SPARKLE_PUBLIC_KEY:-}
if [[ -n "$SPARKLE_FEED_URL" || -n "$SPARKLE_PUBLIC_KEY" ]]; then
    [[ -n "$SPARKLE_FEED_URL" && -n "$SPARKLE_PUBLIC_KEY" ]] || {
        echo "error: Sparkle needs both YARDLET_SPARKLE_FEED_URL and YARDLET_SPARKLE_PUBLIC_KEY" >&2; exit 1; }
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $SPARKLE_FEED_URL" \
        -c "Add :SUPublicEDKey string $SPARKLE_PUBLIC_KEY" \
        -c "Add :SUEnableAutomaticChecks bool true" \
        -c "Add :SUScheduledCheckInterval integer 14400" \
        -c "Add :SUAutomaticallyUpdate bool true" \
        -c "Add :SUVerifyUpdateBeforeExtraction bool true" "$CONTENTS_DIR/Info.plist"
    echo "Sparkle updates: $SPARKLE_FEED_URL" >&2
else
    echo "Sparkle updates: off (no YARDLET_SPARKLE_FEED_URL and YARDLET_SPARKLE_PUBLIC_KEY)" >&2
fi
RELAY_URL=${YARDLET_RELAY_URL:-}
if [[ -z "$RELAY_URL" && -f "$PROJECT_ROOT/Packaging/RelayURL" ]]; then
    RELAY_URL=$(head -n 1 "$PROJECT_ROOT/Packaging/RelayURL" | tr -d '[:space:]')
fi
if [[ -n "$RELAY_URL" ]]; then
    /usr/libexec/PlistBuddy -c "Add :YardletRelayURL string $RELAY_URL" "$CONTENTS_DIR/Info.plist"
    echo "Relay: built in" >&2
else
    echo "Relay: none built in (Packaging/RelayURL is absent)" >&2
fi
RELAY_ALTERNATE_URL=${YARDLET_RELAY_ALTERNATE_URL:-}
if [[ -z "$RELAY_ALTERNATE_URL" && -f "$PROJECT_ROOT/Packaging/RelayAlternateURL" ]]; then
    RELAY_ALTERNATE_URL=$(head -n 1 "$PROJECT_ROOT/Packaging/RelayAlternateURL" | tr -d '[:space:]')
fi
if [[ -n "$RELAY_URL" && -n "$RELAY_ALTERNATE_URL" ]]; then
    /usr/libexec/PlistBuddy -c "Add :YardletRelayAlternateURL string $RELAY_ALTERNATE_URL" "$CONTENTS_DIR/Info.plist"
    echo "Relay: a second address built in" >&2
fi
install_executable NativeHarnessClient "$MACOS_DIR/Yardlet"

[[ "$ICON_WORK_DIR" == "$PROJECT_ROOT/.build/YardletIconAssets" ]]
if [[ -e "$ICON_WORK_DIR" ]]; then
    [[ ! -L "$ICON_WORK_DIR" ]]
    rm -rf "$ICON_WORK_DIR"
fi
mkdir -p "$ICON_SET_DIR"
cp "$PROJECT_ROOT/Packaging/AppIcon-1024.png" "$MACOS_ICON"
sips -z 16 16 "$MACOS_ICON" --out "$ICON_SET_DIR/icon_16x16.png" >/dev/null
sips -z 32 32 "$MACOS_ICON" --out "$ICON_SET_DIR/icon_16x16@2x.png" >/dev/null
cp "$ICON_SET_DIR/icon_16x16@2x.png" "$ICON_SET_DIR/icon_32x32.png"
sips -z 64 64 "$MACOS_ICON" --out "$ICON_SET_DIR/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$MACOS_ICON" --out "$ICON_SET_DIR/icon_128x128.png" >/dev/null
sips -z 256 256 "$MACOS_ICON" --out "$ICON_SET_DIR/icon_128x128@2x.png" >/dev/null
cp "$ICON_SET_DIR/icon_128x128@2x.png" "$ICON_SET_DIR/icon_256x256.png"
sips -z 512 512 "$MACOS_ICON" --out "$ICON_SET_DIR/icon_256x256@2x.png" >/dev/null
cp "$ICON_SET_DIR/icon_256x256@2x.png" "$ICON_SET_DIR/icon_512x512.png"
cp "$MACOS_ICON" "$ICON_SET_DIR/icon_512x512@2x.png"
rm -f "$RESOURCES_DIR/AppIcon.icns" "$RESOURCES_DIR/Assets.car"
iconutil -c icns "$ICON_SET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"

RESOURCE_BUNDLE="$BIN_DIR/NativeHarnessClient_NativeHarnessClient.bundle"
if [[ -d "$RESOURCE_BUNDLE" ]]; then
    rm -rf "$RESOURCES_DIR/NativeHarnessClient_NativeHarnessClient.bundle"
    for localization in "$RESOURCE_BUNDLE"/*.lproj; do
        [[ -d "$localization" ]] || continue
        /usr/bin/ditto "$localization" "$RESOURCES_DIR/${localization:t}"
    done
    /usr/bin/ditto "$RESOURCE_BUNDLE/public_suffix_list.dat" "$RESOURCES_DIR/public_suffix_list.dat"
    /usr/bin/ditto "$RESOURCE_BUNDLE/mermaid.min.js" "$RESOURCES_DIR/mermaid.min.js"
    rm -rf "$RESOURCES_DIR/Creatures"
    /usr/bin/ditto "$RESOURCE_BUNDLE/Creatures" "$RESOURCES_DIR/Creatures"
    rm -rf "$RESOURCES_DIR/HarnessLogos"
    logo_assets=("$PROJECT_ROOT/Sources/NativeHarnessClient/Resources/HarnessLogos"/*.png(N))
    if (( ${#logo_assets} > 0 )); then
        mkdir -p "$RESOURCES_DIR/HarnessLogos"
        for logo in "${logo_assets[@]}"; do
            /usr/bin/ditto "$RESOURCE_BUNDLE/${logo:t}" "$RESOURCES_DIR/HarnessLogos/${logo:t}"
        done
    fi
fi

SWIFTTERM_BUNDLE="$BIN_DIR/SwiftTerm_SwiftTerm.bundle"
rm -rf "$APP_DIR/SwiftTerm_SwiftTerm.bundle"
if [[ -d "$SWIFTTERM_BUNDLE" ]]; then
    rm -rf "$RESOURCES_DIR/SwiftTerm_SwiftTerm.bundle"
    /usr/bin/ditto "$SWIFTTERM_BUNDLE" "$RESOURCES_DIR/SwiftTerm_SwiftTerm.bundle"
fi

cp "$PROJECT_ROOT/THIRD_PARTY_NOTICES.md" "$RESOURCES_DIR/THIRD_PARTY_NOTICES.md"
/usr/bin/ditto "$SCRCPY_SERVER" "$RESOURCES_DIR/scrcpy-server"
rm -f "$RESOURCES_DIR/CHROMIUM_CREDITS.html"

HELPERS_DIR="$CONTENTS_DIR/Helpers"
mkdir -p "$HELPERS_DIR"
install_executable yardlet-mcp "$HELPERS_DIR/yardlet-mcp"
install_executable yardlet-lid-helper "$HELPERS_DIR/yardlet-lid-helper"
LAUNCH_DAEMONS_DIR="$CONTENTS_DIR/Library/LaunchDaemons"
rm -rf "$LAUNCH_DAEMONS_DIR"
mkdir -p "$LAUNCH_DAEMONS_DIR"
LID_HELPER_LABEL="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$CONTENTS_DIR/Info.plist").lid-helper"
sed -e "s|@LABEL@|$LID_HELPER_LABEL|g" "$PROJECT_ROOT/Packaging/LidHelper-LaunchDaemon.plist" \
    > "$LAUNCH_DAEMONS_DIR/$LID_HELPER_LABEL.plist"
/usr/bin/plutil -lint -s "$LAUNCH_DAEMONS_DIR/$LID_HELPER_LABEL.plist"
SIMULATOR_HOST_APP="$HELPERS_DIR/Yardlet Simulator Host.app"
rm -rf "$SIMULATOR_HOST_APP"
mkdir -p "$SIMULATOR_HOST_APP/Contents/MacOS"
install_executable YardletSimulatorHost "$SIMULATOR_HOST_APP/Contents/MacOS/Yardlet Simulator Host"
sed -e "s|@BUNDLE_IDENTIFIER@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$CONTENTS_DIR/Info.plist").simulator-host|g" \
    -e "s|@SHORT_VERSION@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$CONTENTS_DIR/Info.plist")|g" \
    -e "s|@BUNDLE_VERSION@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$CONTENTS_DIR/Info.plist")|g" \
    "$PROJECT_ROOT/Packaging/SimulatorHost-Info.plist" > "$SIMULATOR_HOST_APP/Contents/Info.plist"
/usr/bin/plutil -lint -s "$SIMULATOR_HOST_APP/Contents/Info.plist"
AGENT_HOST_APP="$HELPERS_DIR/Yardlet Agents.app"
rm -rf "$AGENT_HOST_APP"
mkdir -p "$AGENT_HOST_APP/Contents/MacOS" "$AGENT_HOST_APP/Contents/Resources"
install_executable YardletAgentHost "$AGENT_HOST_APP/Contents/MacOS/Yardlet Agents"
sed -e "s|@BUNDLE_IDENTIFIER@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$CONTENTS_DIR/Info.plist").agents|g" \
    -e "s|@SHORT_VERSION@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$CONTENTS_DIR/Info.plist")|g" \
    -e "s|@BUNDLE_VERSION@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$CONTENTS_DIR/Info.plist")|g" \
    "$PROJECT_ROOT/Packaging/AgentHost/Info.plist" > "$AGENT_HOST_APP/Contents/Info.plist"
/usr/bin/plutil -lint -s "$AGENT_HOST_APP/Contents/Info.plist"
cp "$RESOURCES_DIR/AppIcon.icns" "$AGENT_HOST_APP/Contents/Resources/AppIcon.icns"
for localization in "$PROJECT_ROOT/Packaging/AgentHost"/*.lproj(N); do
    /usr/bin/ditto "$localization" "$AGENT_HOST_APP/Contents/Resources/${localization:t}"
done
COMPUTER_USE_APP="$HELPERS_DIR/Yardlet Computer Use.app"
rm -rf "$COMPUTER_USE_APP"
mkdir -p "$COMPUTER_USE_APP/Contents/MacOS" "$COMPUTER_USE_APP/Contents/Resources"
install_executable YardletComputerUse "$COMPUTER_USE_APP/Contents/MacOS/Yardlet Computer Use"
sed -e "s|@BUNDLE_IDENTIFIER@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$CONTENTS_DIR/Info.plist").computer-use|g" \
    -e "s|@SHORT_VERSION@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$CONTENTS_DIR/Info.plist")|g" \
    -e "s|@BUNDLE_VERSION@|$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$CONTENTS_DIR/Info.plist")|g" \
    "$PROJECT_ROOT/Packaging/ComputerUse/Info.plist" > "$COMPUTER_USE_APP/Contents/Info.plist"
/usr/bin/plutil -lint -s "$COMPUTER_USE_APP/Contents/Info.plist"
cp "$RESOURCES_DIR/AppIcon.icns" "$COMPUTER_USE_APP/Contents/Resources/AppIcon.icns"

if [[ -e "$FRAMEWORKS_DIR" ]]; then
    [[ ! -L "$FRAMEWORKS_DIR" ]]
    rm -rf "$FRAMEWORKS_DIR"
fi
if [[ -n "$CEF_DIR" ]]; then
    SHORT_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$CONTENTS_DIR/Info.plist")
    BUNDLE_VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$CONTENTS_DIR/Info.plist")
    BASE_IDENTIFIER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$CONTENTS_DIR/Info.plist")
    HOST_APP="$FRAMEWORKS_DIR/Yardlet Browser Host.app"
    HOST_IDENTIFIER="$BASE_IDENTIFIER.browser-host"
    HOST_FRAMEWORKS="$HOST_APP/Contents/Frameworks"
    mkdir -p "$HOST_APP/Contents/MacOS" "$HOST_FRAMEWORKS"

    CEF_FRAMEWORK_SOURCE="$CEF_DIR/Release/Chromium Embedded Framework.framework"
    [[ -d "$CEF_FRAMEWORK_SOURCE" ]]
    cp "$CEF_DIR/CREDITS.html" "$RESOURCES_DIR/CHROMIUM_CREDITS.html"
    CEF_FRAMEWORK="$HOST_FRAMEWORKS/Chromium Embedded Framework.framework"
    mkdir -p "$CEF_FRAMEWORK/Versions"
    /usr/bin/ditto "$CEF_FRAMEWORK_SOURCE" "$CEF_FRAMEWORK/Versions/A"
    typeset -A cef_keep_lprojs=()
    for app_lproj in "$PROJECT_ROOT/Sources/NativeHarnessClient/Resources"/*.lproj(N); do
        lproj_code=${${app_lproj:t}%.lproj}
        case "$lproj_code" in
            Base) continue ;;
            zh-Hans|zh-Hans-*) cef_lproj="zh_CN.lproj" ;;
            zh-Hant|zh-Hant-*) cef_lproj="zh_TW.lproj" ;;
            pt-BR) cef_lproj="pt_BR.lproj" ;;
            pt-PT) cef_lproj="pt_PT.lproj" ;;
            *) cef_lproj="${lproj_code//-/_}.lproj" ;;
        esac
        cef_keep_lprojs[$cef_lproj]=1
    done
    cef_keep_lprojs[en.lproj]=1
    for localization in "$CEF_FRAMEWORK/Versions/A/Resources"/*.lproj(N); do
        if [[ -z "${cef_keep_lprojs[${localization:t}]:-}" ]]; then
            rm -rf "$localization"
        fi
    done
    ln -s A "$CEF_FRAMEWORK/Versions/Current"
    for entry in "Chromium Embedded Framework" Libraries Resources; do
        ln -s "Versions/Current/$entry" "$CEF_FRAMEWORK/$entry"
    done

    for suffix in "" " (Alerts)" " (GPU)" " (Plugin)" " (Renderer)"; do
        helper_name="Yardlet Helper$suffix"
        helper_app="$HOST_FRAMEWORKS/$helper_name.app"
        identifier_suffix=${${suffix//[() ]/}:l}
        helper_identifier="$BASE_IDENTIFIER.helper${identifier_suffix:+.$identifier_suffix}"
        mkdir -p "$helper_app/Contents/MacOS"
        install_executable YardletCEFHelper "$helper_app/Contents/MacOS/$helper_name"
        sed -e "s|@EXECUTABLE_NAME@|$helper_name|g" \
            -e "s|@BUNDLE_IDENTIFIER@|$helper_identifier|g" \
            -e "s|@SHORT_VERSION@|$SHORT_VERSION|g" \
            -e "s|@BUNDLE_VERSION@|$BUNDLE_VERSION|g" \
            "$PROJECT_ROOT/Packaging/CEF/Helper-Info.plist" > "$helper_app/Contents/Info.plist"
    done

    install_executable YardletBrowserHost "$HOST_APP/Contents/MacOS/Yardlet Browser Host"
    sed -e "s|@BUNDLE_IDENTIFIER@|$HOST_IDENTIFIER|g" \
        -e "s|@SHORT_VERSION@|$SHORT_VERSION|g" \
        -e "s|@BUNDLE_VERSION@|$BUNDLE_VERSION|g" \
        "$PROJECT_ROOT/Packaging/CEF/BrowserHost-Info.plist" > "$HOST_APP/Contents/Info.plist"
fi
mkdir -p "$FRAMEWORKS_DIR"
/usr/bin/ditto "$BIN_DIR/Sparkle.framework" "$FRAMEWORKS_DIR/Sparkle.framework"

"$PROJECT_ROOT/scripts/sign-app.sh" "$APP_DIR"
echo "$APP_DIR"
