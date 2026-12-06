#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
arguments=("$@")
suites='\.(ConversationBlankFrame|ConversationFind|ConversationSelection|TranscriptReading|TranscriptAutoFollow|ConversationTopLoading|ConversationSendJump|ConversationSwitchFrame|ConversationTurnWindowRendering|ConversationTurnHost|ConversationReopenGap|CodexTimelineReading|CodexTimelineNavigation|ConversationAnchorMigration|StreamingWindowRedraw|ConversationFollowUpPlacement|TaskWorkspaceRestoration|ConversationScrollOverCodeBlock)Tests/|\.TranscriptProseRenderingTests/testGoingToAMatchInATextOrATableBringsItToTheMiddle$'
selection=()
skip_build=0
verbose=()
workers=4
times_file=".build/xctest-stack-times.tsv"
while (( $# )); do
  case $1 in
    --skip-build) skip_build=1 ;;
    -v|--verbose) verbose=(-v) ;;
    --filter|--skip|--num-workers|--times-file)
      (( $# >= 2 )) || { print -u2 "test-conversation-stack.sh: $1 needs a value"; exit 2; }
      case $1 in
        --num-workers) workers=$2 ;;
        --times-file) times_file=$2 ;;
        *) selection+=("$1" "$2") ;;
      esac
      shift ;;
    *) print -u2 "test-conversation-stack.sh: unknown option $1"; exit 2 ;;
  esac
  shift
done
source scripts/heavy-lock.sh && take_heavy_lock "${0:A}" "${arguments[@]}"

if (( ! skip_build )); then
  build_jobs=()
  [[ -n "${CI:-}" ]] || build_jobs=(-j 4)
  swift build --build-system native --build-tests "${build_jobs[@]}"
fi
bundles=("$(swift build --build-system native --show-bin-path)"/*PackageTests.xctest(N))
(( ${#bundles} == 1 )) || { print -u2 "test-conversation-stack.sh: expected one test bundle, found ${#bundles}"; exit 1; }
tests=$(mktemp -t yardlet-conversation-stack-tests)
trap 'rm -f "$tests"' EXIT
swift test --build-system native list --skip-build --disable-swift-testing > "$tests"
export YARDLET_CONVERSATION_ROW_LIST=0
times_args=()
[[ -n "$times_file" ]] && times_args=(--times-file "$times_file")
python3 -I scripts/xctest-batches.py --bundle "$bundles[1]" --tests "$tests" --workers "$workers" \
  "${times_args[@]}" --filter "$suites" "${selection[@]}" "${verbose[@]}"
