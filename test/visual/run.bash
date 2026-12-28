#!/usr/bin/env bash
# Panel screenshots from recorded module data; see test/README.md.
#   run.bash record            environment: MODULES, DURATION, FORCE
#   run.bash check  [backend|scenario|backend-scenario ...]
#   run.bash update [backend|scenario|backend-scenario ...]
set -u
ROOT=$(cd -- "${BASH_SOURCE[0]%/*}/../.." && pwd) || exit 2
HERE=$ROOT/test/visual
START=${NOLIFEBAR_START:-$ROOT/bin/nolifebar-start}
OUT=${VISUAL_RESULTS:-$HERE/out}
GEOMETRY=2560x40x24
cd "$ROOT" || exit 2 # The shipped config uses icon paths relative to the checkout.
source "$HERE/readme-images.bash" || exit 2

work=$(mktemp -d "${TMPDIR:-/tmp}/nolifebar-visual-XXXXXX") || exit 2
bar='' xvfb='' runtime=''
stop_panel() {
    if [[ -n $bar ]]; then kill -TERM "$bar" 2>/dev/null; wait "$bar" 2>/dev/null; bar=''; fi
    if [[ -n $xvfb ]]; then kill -TERM "$xvfb" 2>/dev/null; wait "$xvfb" 2>/dev/null; xvfb=''; fi
    if [[ -n $runtime ]]; then rm -rf -- "/tmp/nolifebar--${runtime:?}"; runtime=''; fi
}
trap 'stop_panel; rm -rf -- "${work:?}"' EXIT
trap 'exit 130' INT TERM
die() { printf 'visual: %s\n' "$*" >&2; exit 2; }
need() { local tool; for tool; do command -v "$tool" >/dev/null || die "missing $tool; use: nix run .#test-visual"; done; }

# The launcher derives its runtime directory from the config name. A unique name
# keeps this panel away from the FIFOs of the user's running one.
start_panel() {
    runtime=${work##*/}-$1.rc
    printf 'source %q\n' "$HERE/panel.rc" > "$work/$runtime"
    "$START" "$work/$runtime" > "$work/log" 2>&1 &
    bar=$!
}

declare -A configs=(
    [dzen2]=$ROOT/lib/nolifebar/cfg-top-bar.rc
    [lemonbar]=$ROOT/lib/nolifebar/cfg-lemonbar.rc
)

record() {
    local -x VISUAL_CONFIG=${VISUAL_CONFIG:-${configs[dzen2]}}
    local duration=${DURATION:-90} name file failed=0 recorded=0
    local -a names wanted=()
    [[ $duration =~ ^[1-9][0-9]*$ ]] || die 'DURATION must be a number of seconds'
    if [[ -n ${MODULES:-} ]]; then read -r -a names <<< "${MODULES//,/ }"
    else mapfile -t names < <(bash -c 'source "$1" >/dev/null; printf "%s\n" "${CFG_MODULES[@]}"' _ "$VISUAL_CONFIG"); fi
    for name in "${names[@]}"; do
        [[ $name != *.* ]] || die "expected a module name, got $name"
        file=$HERE/data/normal/$name.bash
        if [[ -f $file && $(head -n 1 "$file") == '# synthetic'* && ${FORCE:-0} != 1 ]]; then
            [[ -z ${MODULES:-} ]] || printf '%-12s kept: synthetic, FORCE=1 replaces it\n' "$name"
        elif [[ -f $file && -z ${MODULES:-} ]]; then :
        else wanted+=("$name"); fi
    done
    ((${#wanted[@]})) || { echo 'Nothing to record.'; return 0; }

    export VISUAL_MODE=record VISUAL_MODULES="${wanted[*]}" VISUAL_OUT=$work/new
    mkdir -p "$VISUAL_OUT" "$HERE/data/normal"
    start_panel record
    local -a skipped=()
    local start=$SECONDS announced=0
    while ((SECONDS < start + duration)) && kill -0 "$bar" 2>/dev/null; do
        sleep 1
        skipped=("$VISUAL_OUT"/*.nocollector); [[ -e ${skipped[0]} ]] || skipped=()
        ((${#skipped[@]} < ${#wanted[@]})) || break
        if ((!announced && SECONDS > start + 1)); then
            announced=1; printf 'Recording for %s s: %s\n' "$duration" "${wanted[*]}"
        fi
    done
    stop_panel
    for name in "${wanted[@]}"; do
        if [[ -f $VISUAL_OUT/$name.nocollector ]]; then
            printf '%-12s no collector, nothing to record\n' "$name"
        elif [[ -s $VISUAL_OUT/$name.bash ]] && bash -n "$VISUAL_OUT/$name.bash"; then
            mv "$VISUAL_OUT/$name.bash" "$HERE/data/normal/$name.bash"
            recorded=1; printf '%-12s recorded\n' "$name"
        else
            failed=1; printf '%-12s FAILED: no data, existing file kept\n' "$name"
            grep -aE "mod_$name( |\$)" "$work/log" | tail -n 5
        fi
    done
    ((!recorded)) || echo 'Review the files for private data before committing.'
    return "$failed"
}

shot() { import -silent -window root -strip "png24:$1" 2>/dev/null; }
differing() { compare -metric AE "$1" "$2" null: 2>&1 | grep -oE '^[0-9.e+]+' || echo error; }
log_errors() { grep -aE 'ERROR\||module stopped|^[^|]*Module mod_.* not found' "$work/log"; }

# Stop as soon as the panel matches; the caller decides what a timeout means.
wait_match() {
    local deadline=$((SECONDS + 20))
    while ((SECONDS < deadline)); do
        if shot "$work/actual.png" && [[ $(differing "$work/actual.png" "$1") == 0 ]]; then
            sleep 1 # The match must not be a passing state.
            shot "$work/actual.png"
            [[ $(differing "$work/actual.png" "$1") != 0 ]] || return 0
        fi
        sleep .2
    done
    return 1
}
wait_stable() {
    local deadline=$((SECONDS + 30)) since=$SECONDS
    shot "$work/previous.png"
    while ((SECONDS < deadline)); do
        sleep .3
        shot "$work/actual.png" || continue
        if [[ $(differing "$work/actual.png" "$work/previous.png") != 0 ]]; then
            since=$SECONDS; cp "$work/actual.png" "$work/previous.png"
        elif ((SECONDS - since >= 4)); then return 0; fi
    done
    return 1
}

# Only implicit backend choices depend on the shipped configs. An explicit
# backend can also run with a caller-supplied VISUAL_CONFIG.
select_scenarios() {
    local backend scenario name arg dir matched
    local -A seen=()
    local -a scenarios=(normal) available=() names=()
    for dir in "$HERE"/data/*; do
        [[ -d $dir && ${dir##*/} != normal && ${dir##*/} != no-data ]] || continue
        scenarios+=("${dir##*/}")
    done
    scenarios+=(no-data)
    for backend in dzen2 lemonbar; do
        [[ -f ${configs[$backend]} ]] && available+=("$backend")
        for scenario in "${scenarios[@]}"; do names+=("$backend-$scenario"); done
    done
    names+=(lemonbar-clicks)
    (($#)) || set -- "${available[@]}"
    selected=()
    for arg; do
        matched=0
        for name in "${names[@]}"; do
            backend=${name%%-*}
            [[ $arg == "$backend" || $arg == "$name" ||
               ( $arg == "${name#*-}" && -f ${configs[$backend]} ) ]] || continue
            matched=1
            [[ -z ${seen[$name]:-} ]] || continue
            seen[$name]=1
            if [[ $mode == update && $name == lemonbar-clicks ]]; then
                echo "skip  $name: no picture to update"
            else selected+=("$name"); fi
        done
        ((matched)) || die "unknown name $arg; known names: ${names[*]}"
    done
    ((${#seen[@]})) || die 'no backend configs found'
}

run_scenario() {
    local mode=$1 scenario=$2 expected=$HERE/expected/$2.png status=0 kind
    local backend=${2%%-*} data=${2#*-} deadline real_xdotool
    local -x PATH=$PATH
    local -x VISUAL_CONFIG=${VISUAL_CONFIG:-${configs[$backend]}}
    [[ -f $VISUAL_CONFIG ]] || die "missing config $VISUAL_CONFIG"
    need "$backend"
    export VISUAL_MODE=replay VISUAL_MODULES='' VISUAL_BACKEND=$backend
    case $data in
        no-data) export VISUAL_DATA='' ;;
        normal|clicks) export VISUAL_DATA=$HERE/data/normal ;;
        *) export VISUAL_DATA="$HERE/data/$data $HERE/data/normal" ;;
    esac
    # Collectors are replaced, but modules still check that their tools exist.
    mkdir -p "$work/stub"
    printf '#!/bin/sh\nexit 1\n' > "$work/stub/nvidia-smi"; chmod +x "$work/stub/nvidia-smi"
    : > "$work/display"
    Xvfb -displayfd 9 -noreset -screen 0 "$GEOMETRY" 9> "$work/display" 2> "$work/xvfb.log" &
    xvfb=$!
    deadline=$((SECONDS + 10))
    until [[ -s $work/display ]]; do
        ((SECONDS < deadline)) && kill -0 "$xvfb" 2>/dev/null ||
            { tail "$work/xvfb.log" >&2; die 'Xvfb did not start'; }
        sleep .05
    done
    export DISPLAY=:$(<"$work/display")
    if [[ $scenario == lemonbar-clicks ]]; then
        source "$HERE/clicks.bash" || die 'cannot load clicks.bash'
        start_click_panel
    else
        PATH=$PATH:$work/stub
        start_panel "$scenario"
    fi

    if [[ $scenario == lemonbar-clicks ]]; then
        check_clicks || status=1
    elif [[ $mode == update ]]; then
        wait_stable || { echo "$scenario: picture keeps changing"; status=1; }
    elif [[ ! -f $expected ]]; then
        echo "$scenario: no expected picture; run: make test-visual-update"; wait_stable; status=1
    elif ! wait_match "$expected"; then
        echo "$scenario: $(differing "$work/actual.png" "$expected") pixels differ"; status=1
    fi
    # Before stopping: modules also complain about pipes closed by the shutdown.
    if log_errors; then echo "$scenario: errors in the panel log"; status=1; fi
    stop_panel

    mkdir -p "$OUT"
    for kind in log.txt actual.png expected.png diff.png; do rm -f -- "${OUT:?}/${scenario:?}.$kind"; done
    if ((status)); then
        cp "$work/log" "$OUT/$scenario.log.txt"
        cp "$work/actual.png" "$OUT/$scenario.actual.png"
        if [[ -f $expected ]]; then
            cp "$expected" "$OUT/$scenario.expected.png"
            compare "$work/actual.png" "$expected" "$OUT/$scenario.diff.png" 2>/dev/null
        fi
        printf 'FAIL  %s  see %s\n' "$scenario" "$OUT"
    elif [[ $mode == check ]]; then printf 'OK    %s\n' "$scenario"
    elif [[ -f $expected && $(differing "$work/actual.png" "$expected") == 0 ]]; then printf 'same  %s\n' "$scenario"
    else mkdir -p "${expected%/*}"; cp "$work/actual.png" "$expected"; printf 'NEW   %s  look at %s\n' "$scenario" "$expected"; fi
    return "$status"
}

# The pictures in README.md are cut from the expected ones, see readme-images.bash.
readme_scenario() {
    local mode=$1 scenario=$2 expected=$HERE/expected/$2.png image=docs/images/$2.png
    local fresh=$work/readme.png
    [[ ${scenario#*-} == @(normal|alert) && -f $expected ]] || return 0
    readme_image "${scenario%%-*}" "$expected" "$fresh" "$work" ||
        { printf 'FAIL  %s  cannot make %s\n' "$scenario" "$image"; return 1; }
    [[ ! -f $ROOT/$image || $(differing "$fresh" "$ROOT/$image") != 0 ]] || return 0
    if [[ $mode == check ]]; then
        printf 'FAIL  %s  %s is missing or out of date; run: make test-visual-update SCENARIOS=%s\n' \
            "$scenario" "$image" "$scenario"
        return 1
    fi
    mkdir -p "$ROOT/docs/images" && cp "$fresh" "$ROOT/$image" || return 1
    printf 'NEW   %s  look at %s\n' "$scenario" "$image"
}

mode=${1:-check}; shift || :
case $mode in
    record) record ;;
    check|update)
        select_scenarios "$@"
        need Xvfb import compare magick awk od
        failed=0
        for scenario in "${selected[@]}"; do
            # A failed update leaves README pictures alone; a check reports both.
            if run_scenario "$mode" "$scenario"; then :
            else failed=1; [[ $mode == check ]] || continue; fi
            readme_scenario "$mode" "$scenario" || failed=1
        done
        exit "$failed" ;;
    *) die "unknown command $mode" ;;
esac
