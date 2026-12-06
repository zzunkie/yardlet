#!/bin/zsh
set -euo pipefail
mode=${1:?usage: cef-webauthn-group.sh list <binary> | patch <binary> <team>}
binary=${2:?usage: cef-webauthn-group.sh list <binary> | patch <binary> <team>}
[[ -f "$binary" ]] || { print -u2 "error: $binary does not exist"; exit 1; }

case $mode in
list)
    /usr/bin/perl -0777 -ne '
        my %seen;
        while (/(?<![\x20-\x7e])([A-Z0-9]{0,10}\.[A-Za-z0-9.-]{1,80}?\.webauthn(?:-uvk)?)\0/g) { $seen{$1}++ }
        print "$_\n" for sort keys %seen;
    ' "$binary"
    ;;
patch)
    team=${3:?usage: cef-webauthn-group.sh patch <binary> <team>}
    [[ "$team" =~ '^[A-Z0-9]{10}$' ]] || { print -u2 "error: $team is not a ten-character team identifier"; exit 1; }
    /usr/bin/perl -0777 -i -pe '
        BEGIN { $team = shift @ARGV }
        my %replacement = (
            ".org.chromium.Chromium.webauthn"     => "$team.com.zzunkie.webauthn",
            ".org.chromium.Chromium.webauthn-uvk" => "$team.com.zzunkie.webauthn-uvk",
        );
        for my $from (sort keys %replacement) {
            my $to = $replacement{$from};
            die "length differs: $from -> $to\n" unless length($from) == length($to);
            my $before = () = /(?<![\x20-\x7e])\Q$from\E\0/g;
            my $after = () = /(?<![\x20-\x7e])\Q$to\E\0/g;
            if ($before == 0 && $after == 1) { next }  # already patched for this team
            die "expected one \"$from\", found $before (and $after \"$to\")\n" unless $before == 1 && $after == 0;
            s/(?<![\x20-\x7e])\Q$from\E(?=\0)/$to/;
        }
    ' "$team" "$binary"
    print -u2 "CEF keychain groups now: $(print -l -- "${(@f)$("$0" list "$binary")}" | /usr/bin/paste -sd ' ' -)"
    ;;
*)
    print -u2 "usage: cef-webauthn-group.sh list <binary> | patch <binary> <team>"
    exit 2
    ;;
esac
