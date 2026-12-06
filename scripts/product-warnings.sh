#!/bin/zsh
set -euo pipefail
(( $# == 1 )) || { print -u2 "usage: product-warnings.sh <build log>"; exit 2 }
warnings=$(perl -ne 's/\e\[[0-9;]*m//g; print if m{^/(?!.*/\.build/).*/Sources/[^:]+:\d+:\d+: warning:}' "$1" | sort -u)
[[ -n $warnings ]] || { print "No warnings in the product targets."; exit 0 }
lines=("${(@f)warnings}")
print -u2 "${#lines} compiler warning(s) in the product targets, which build with none:"
print -u2 -r -- "$warnings"
exit 1
