#!/bin/zsh
set -euo pipefail
ROOT=${0:A:h:h:h}
cd "$ROOT"
developer_dir=${DEVELOPER_DIR:-$(/usr/bin/xcode-select -p)}
device_type=${YARDLET_SIMULATOR_QA_DEVICE_TYPE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17}
output="$ROOT/.build/simulator-qa/$(/bin/date +%Y%m%d-%H%M%S)"
mkdir -p "$output"

heavy() {
    if [[ -n "${CI:-}" || -n "${YARDLET_HEAVY_LOCK_HELD:-}" ]]; then "$@"; return; fi
    /usr/bin/nice -n 10 /usr/bin/lockf -t 21600 "$HOME/Library/Caches/yardlet-heavy-build.lock" "$@"
}
heavy swift build --build-system native --product YardletSimulatorHost
heavy swift build --build-system native --build-tests

runtime=${YARDLET_SIMULATOR_QA_RUNTIME:-$(/usr/bin/xcrun simctl list runtimes -j | /usr/bin/python3 -I -c '
import json, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable")]
runtimes.sort(key=lambda r: [int(part) for part in r["version"].split(".")])
print(runtimes[-1]["identifier"] if runtimes else "")
')}
[[ -n "$runtime" ]] || { print -u2 "error: no iOS simulator runtime is installed"; exit 1; }

name="Yardlet Sim QA $(/usr/bin/openssl rand -hex 3)"
udid=$(/usr/bin/xcrun simctl create "$name" "$device_type" "$runtime")
cleanup() {
    /usr/bin/xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    /usr/bin/xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    print "Deleted $name ($udid)"
}
trap cleanup EXIT INT TERM
print "Made $name ($udid) on $runtime"
/usr/bin/xcrun simctl boot "$udid"
/usr/bin/xcrun simctl bootstatus "$udid" >/dev/null
sleep 15

set +e
YARDLET_SIMULATOR_QA_DEVICE=$udid \
YARDLET_SIMULATOR_QA_DEVELOPER_DIR=$developer_dir \
YARDLET_SIMULATOR_QA_OUTPUT=$output \
    heavy swift test --build-system native --skip-build --filter 'SimulatorHostQATests|SimulatorPanelQATests' 2>&1 | tee "$output/test.log"
result=${pipestatus[1]}
set -e
print "Screenshots and logs: $output"
exit $result
