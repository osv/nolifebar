#!/usr/bin/env bash
# Memory of every module of a running panel, per module and in total.
#   test/perf-memory.bash CONFIG [CHECKOUT]
# Environment: RUNS (3), SETTLE seconds before measuring (20), SKIP modules.
# Runs the real launcher and modules on a private Xvfb. Nothing is drawn: the
# bar command is replaced with cat. The unique config name keeps the runtime
# directory away from the user's panel.
set -u
config=$(realpath "$1") || exit 2
root=$(realpath "${2:-${BASH_SOURCE[0]%/*}/..}") || exit 2
work=$(mktemp -d "${TMPDIR:-/tmp}/nolifebar-memory-XXXXXX") || exit 2
name=${work##*/}.rc panel='' xvfb=''
stop_panel() {
    [[ -z $panel ]] || { kill -TERM "$panel" 2>/dev/null; wait "$panel" 2>/dev/null; panel=''; }
}
trap 'stop_panel; [[ -z $xvfb ]] || kill "$xvfb" 2>/dev/null; rm -rf -- "${work:?}" "/tmp/nolifebar--$name"' EXIT
trap 'exit 130' INT TERM

Xvfb -displayfd 3 -screen 0 1920x1080x24 -nolisten tcp 3> "$work/display" 2>/dev/null &
xvfb=$!
for _ in {1..50}; do [[ ! -s $work/display ]] || break; sleep .1; done
[[ -s $work/display ]] || { echo 'Xvfb did not start' >&2; exit 2; }
DISPLAY=:$(<"$work/display"); export DISPLAY

{
    printf 'source %q\n' "$config"
    printf 'CFG_STATUS_BAR_CMD=(bash -c "exec cat >/dev/null")\nmemory_skip=%q\n' " ${SKIP:-} "
    cat <<'CONFIG'
memory_modules=()
for memory_name in "${CFG_MODULES[@]}"; do
    [[ $memory_skip == *" $memory_name "* ]] || memory_modules+=("$memory_name")
done
CFG_MODULES=("${memory_modules[@]}")
CONFIG
} > "$work/$name"

cd "$root" || exit 2
for ((run = 1; run <= ${RUNS:-3}; run++)); do
    "$root/bin/nolifebar-start" "$work/$name" > "$work/log" 2>&1 &
    panel=$!
    sleep "${SETTLE:-20}"
    # A module and everything it started share a session, led by the broker.
    # Count only Bash processes: collectors such as cava are not our code.
    for stat in /proc/[0-9]*/stat; do
        pid=${stat#/proc/}; pid=${pid%/stat}
        { read -r line < "$stat"; } 2>/dev/null || continue
        read -r _ _ _ session _ <<< "${line##*) }"
        [[ -r /proc/$session/environ ]] || continue
        { tr '\0' '\n' < "/proc/$session/environ"; } 2>/dev/null | grep -qx "RESOURCE_FILE=$work/$name" || continue
        module=$(tr '\0' '\n' < "/proc/$session/environ" | sed -n 's/^MOD_NAME=MOD_//p')
        [[ -n $module && $(< "/proc/$pid/comm") == @(bash|mod_*) ]] || continue
        awk -v module="${module,,}" -v run="$run" '
            $1 == "Pss_Anon:" { pss = $2 } $1 == "Private_Dirty:" { private = $2 }
            END { print run, module, pss, private }' "/proc/$pid/smaps_rollup"
    done >> "$work/samples"
    grep -aE 'ERROR\||module stopped' "$work/log" >&2
    stop_panel
done
awk '
    { pss[$1, $2] += $3; private[$1, $2] += $4; count[$1, $2]++; names[$2]; runs[$1] }
    function median(kind, name,   i, j, n, list, value) {
        n = 0
        for (i in runs) list[++n] = kind == "pss" ? pss[i, name] : kind == "count" ? count[i, name] : private[i, name]
        for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (list[j] < list[i]) { value = list[i]; list[i] = list[j]; list[j] = value }
        return list[int((n + 1) / 2)]
    }
    END {
        for (name in names) {
            p = median("pss", name); d = median("private", name); c = median("count", name)
            printf "%-12s %5d %9d %14d\n", name, c, p, d | "sort"
            tp += p; td += d; tc += c
        }
        close("sort")
        printf "%-12s %5d %9d %14d\n", "total", tc, tp, td
    }' "$work/samples" | sed '1i module        bash  PssAnon,KB PrivateDirty,KB'
