#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
arguments=("$@")
excluded='(Rendering|Render|QA|Snapshot|Visual|Performance|BlankFrame|Hitch|Pixel|MenuWindow|WindowRedraw)Tests|/testReviewRenders$'
selection=()
only_excluded=0
skip_build=0
verbose=()
workers=4
times_file=".build/xctest-times.tsv"
while (( $# )); do
  case $1 in
    --excluded) only_excluded=1 ;;
    --skip-build) skip_build=1 ;;
    -v|--verbose) verbose=(-v) ;;
    --filter|--skip|--num-workers|--times-file)
      (( $# >= 2 )) || { print -u2 "test-fast.sh: $1 needs a value"; exit 2; }
      case $1 in
        --num-workers) workers=$2 ;;
        --times-file) times_file=$2 ;;
        *) selection+=("$1" "$2") ;;
      esac
      shift ;;
    *) print -u2 "test-fast.sh: unknown option $1 (for others, run swift test --build-system native)"
       exit 2 ;;
  esac
  shift
done
if (( only_excluded )); then selection=(--filter "$excluded" "${selection[@]}"); else selection=(--skip "$excluded" "${selection[@]}"); fi
source scripts/heavy-lock.sh && take_heavy_lock "${0:A}" "${arguments[@]}"

python3 -B scripts/perf-bench/test_report.py
python3 -B scripts/test_xctest_batches.py
python3 -B scripts/l10n_test.py
python3 -B scripts/test_check_windows_release.py

if (( ! skip_build )); then
  # No -j: SwiftPM writes its value into every module's compile command, so building with another one
  # than `swift build` and `swift test` do makes each switch between them emit every module again.
  swift build --build-system native --build-tests
fi
bundles=("$(swift build --build-system native --show-bin-path)"/*PackageTests.xctest(N))
(( ${#bundles} == 1 )) || { print -u2 "test-fast.sh: expected one test bundle, found ${#bundles}"; exit 1; }
tests=$(mktemp -t yardlet-tests)
trap 'rm -f "$tests"' EXIT
swift test --build-system native list --skip-build --disable-swift-testing > "$tests"
xctest_status=0
times_args=()
[[ -n "$times_file" ]] && times_args=(--times-file "$times_file")
python3 -I scripts/xctest-batches.py --bundle "$bundles[1]" --tests "$tests" --workers "$workers" \
  "${times_args[@]}" "${selection[@]}" "${verbose[@]}" || xctest_status=$?
print "Swift Testing:"
swift test --build-system native --skip-build --disable-xctest "${selection[@]}" "${verbose[@]}"
exit $xctest_status
