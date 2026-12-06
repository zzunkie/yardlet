take_heavy_lock() {
    local script=$1
    shift
    [[ -n "${CI:-}" || -n "${YARDLET_HEAVY_LOCK_HELD:-}" ]] && return 0
    local lock=$HOME/Library/Caches/yardlet-heavy-build.lock pid=$$ line
    local -a words
    while (( pid > 1 )); do
        line=$(/bin/ps -o ppid=,command= -p $pid 2>/dev/null) || break
        words=(${(z)line})
        [[ ${words[2]:t} == lockf && ${words[(I)*${lock:t}]} -gt 0 ]] && return 0
        pid=${words[1]}
    done
    print -u2 "Waiting for the heavy-build lock ($lock)…"
    exec /usr/bin/env YARDLET_HEAVY_LOCK_HELD=1 /usr/bin/nice -n 10 /usr/bin/lockf -t 21600 "$lock" \
        /bin/zsh "$script" "$@"
}
