#!/bin/zsh
set -euo pipefail
app=$1
qa_home=$2
log=$3
shift 3
[[ "$qa_home" == */browser-host-qa/* ]] || { echo "QA home must be under a browser-host-qa directory" >&2; exit 2; }
mkdir -p "$qa_home"
qa_home=${qa_home:A}
log=${log:A}
environment=(--env "CFFIXED_USER_HOME=$qa_home" --env "HOME=$qa_home" --env "YARDLET_QA_BACKGROUND=1"
    --env "YARDLET_BROWSER_KEYCHAIN=mock")
while (( $# > 0 )) && [[ "$1" != "--" ]]; do
    environment+=(--env "$1")
    shift
done
(( $# > 0 )) && shift
executable="${app:A}/Contents/MacOS/Yardlet"
/usr/bin/open -g -n -F "${environment[@]}" --stdout "$log" --stderr "$log" "$app" --args "$@"
for _ in {1..100}; do
    pid=$(pgrep -n -f "^(/private)?${executable#/private}" || true)
    [[ -n "$pid" ]] && { echo "$pid"; exit 0; }
    sleep 0.1
done
echo "QA app did not start" >&2
exit 1
