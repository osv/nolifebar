#!/usr/bin/env bash
# Shared test vocabulary. Each test runs in its own subshell and helper session.
TEST_ROOT=$(cd -- "${BASH_SOURCE[0]%/*}/.." && pwd)
TEST_BASH=$(command -v bash)
TEST_HELPER=${TEST_HELPER:-$TEST_ROOT/test/io-helper}
BROKER=${MODULE_BROKER_BIN:-$TEST_ROOT/bin/nolifebar-module-broker}
MULTIPLEXER=${MULTIPLEXER_BIN:-$TEST_ROOT/bin/nolifebar-multiplexer}
CORE=$TEST_ROOT/lib/nolifebar
export TEST_ROOT TEST_BASH BROKER MULTIPLEXER CORE

fail() { printf 'FAIL: %s\n' "$*" >&2; return 1; }
skip() { exit 77; }
assert_eq() { [[ $1 == "$2" ]] || { printf 'expected: %q\nactual:   %q\n' "$2" "$1" >&2; return 1; }; }
assert_has() { [[ $1 == *"$2"* ]] || fail "missing $(printf '%q' "$2")"; }
assert_lacks() { [[ $1 != *"$2"* ]] || fail "unexpected $(printf '%q' "$2")"; }
assert_absent() { [[ ! -e $1 ]] || fail "still exists: $1"; }
assert_fails() { if "$@"; then fail "unexpected success: $*"; fi; }
file_text() { text=''; IFS= read -r -d '' text < "$1" || :; }
assert_file() { file_text "$1"; assert_eq "$text" "$2"; }
file_has() { [[ -f $1 ]] || return 1; file_text "$1"; [[ $text == *"$2"* ]]; }
file_equals() { [[ -f $1 ]] || return 1; file_text "$1"; [[ $text == "$2" ]]; }
file_ends() { [[ -f $1 ]] || return 1; file_text "$1"; [[ $text == *"$2" ]]; }
await() {
    local deadline=$(( ${EPOCHREALTIME/./} + 3000000 ))
    until "$@"; do
        (( ${EPOCHREALTIME/./} < deadline )) || fail "deadline: $*" || return
        pause 5
    done
}
expect_file() { await file_has "$1" "$2"; }
expect_file_eq() { await file_equals "$1" "$2"; }

# Headers never contain test data. Byte payloads follow a length-counted header;
# replies are NUL terminated, preserving trailing newlines in Bash variables.
rpc_reply() {
    local packet
    IFS= read -r -d '' -t 10 packet <&"$helper_read" || { fail 'helper stopped or timed out'; return 1; }
    [[ $packet == OK\ * ]] || { fail "${packet#ERR }"; return 1; }
    reply=${packet#*$'\n'}
}
rpc() { printf '%s\n' "$*" >&"$helper_write"; rpc_reply; }
send() {
    local LC_ALL=C channel=$1 data=$2
    printf 'send %s %s\n%s' "$channel" "${#data}" "$data" >&"$helper_write"
    rpc_reply
}
send_nul() {
    local LC_ALL=C channel=$1 data=$2
    printf 'send %s %s\n%s\0' "$channel" "$(( ${#data} + 1 ))" "$data" >&"$helper_write"
    rpc_reply
}
repeat() { local _test_repeat_spaces; printf -v _test_repeat_spaces '%*s' "$2" ''; printf -v "$3" '%s' "${_test_repeat_spaces// /$1}"; }
pause() { rpc "sleep $1"; }
clock_ms() { rpc clock; clock=$reply; }
open_fifo() { rpc "open $1 $2"; }
close_channel() { rpc "close $1"; }
pipe_size() { rpc "size $1 $2"; }
expect_quiet() { rpc "quiet $1 ${2:-80}"; }
read_line() { rpc "line $1 ${2:-3000}"; line=$reply; }
expect_line() { read_line "$1" "${3:-3000}"; assert_eq "$line" "$2"; }
expect_frame() {
    local expected=$1 deadline=$(( ${EPOCHREALTIME/./} + 3000000 ))
    while :; do
        read_line output
        frames+=$line
        [[ $line == "$expected" ]] && break
        (( ${EPOCHREALTIME/./} < deadline )) || { fail "missing frame: $expected"; return 1; }
    done
}
drain() { rpc "drain $1"; }
alive() { rpc "alive ${1:-$proc}"; }
signal() {
    local target=${2:-$pid} signum
    case $1 in USR1) signum=10;; USR2) signum=12;; TERM) signum=15;; KILL) signum=9;; *) signum=$1;; esac
    rpc "signal $target $signum"
}
# A click or a script message for the module of the fixture, one line of in_test.
message() { send msg "$1"$'\n'; }
expect_exit() { rpc "wait ${2:-$proc} ${3:-3000}"; assert_eq "$reply" "$1"; }
stop() { signal TERM; rpc "wait $proc 3000"; }

stub() {
    { printf '#!%s\n' "$TEST_BASH"; cat; } > "$TMP_DIR/bin/$1"
    chmod +x "$TMP_DIR/bin/$1"
}
module_definitions() {
    local source
    source=$(<"$CORE/mod_$1")
    [[ $source == *$'\ncom_module_run' ]] || { fail "unexpected lifecycle: $1"; return 1; }
    printf '%s\n' "${source%$'\ncom_module_run'}"
}
start_shell() {
    next_process=$((next_process+1)); proc=p$next_process
    cat > "$TMP_DIR/$proc.bash"
    export -p > "$TMP_DIR/$proc.env"
    rpc "spawn $proc $TMP_DIR/$proc.bash ${1:-0} $TMP_DIR/$proc.env"
    pid=$reply
}
start_module() {
    # com_module_run, removed by module_definitions, loads the backend first.
    { module_definitions "$1"; printf 'com_backend_load\n'; cat; } > "$TMP_DIR/module.bash"
    start_shell < "$TMP_DIR/module.bash"
}
run_module() {
    start_module "$1"
    expect_exit 0
    drain "$proc.out"; output=$reply
    drain "$proc.err"; diagnostics=$reply
}
start_broker() {
    local args
    args=''; if (($#)); then printf -v args '%q ' "$@"; fi
    start_shell 1 <<SCRIPT
exec "\$BROKER" --output "\$FIFO_FILE" --source-fd 3 $args
SCRIPT
    expect_event R
}
start_idle_broker() {
    local args
    args=''; if (($#)); then printf -v args '%q ' "$@"; fi
    start_shell <<SCRIPT
exec "\$BROKER" --output "\$FIFO_FILE" $args
SCRIPT
    expect_event R
}
expect_event() { rpc "event $proc.out ${2:-3000}"; assert_eq "$reply" "$1"; }
respond() { send_nul "$proc.in" "F${1:-}"; }
source_send() { send "$proc.source" "$1"; }
input() { send "$proc.in" "$1"; }

children() { read -r -a child_pids < "/proc/$pid/task/$pid/children" || :; }
process_exists() { [[ -e /proc/$1 ]]; }
process_running() {
    local stat
    [[ -r /proc/$1/stat ]] || return 1
    stat=$(<"/proc/$1/stat"); stat=${stat##*) }
    [[ $stat != Z\ * ]]
}
process_gone() { ! process_exists "$1"; }
process_stopped() { ! process_running "$1"; }
assert_children_gone() { local child; for child in "$@"; do assert_absent "/proc/$child"; done; }
tree_fds() {
    local -a ids=("$pid") kids fds
    local i node
    tree=''
    for ((i=0; i<${#ids[@]}; i++)); do
        node=${ids[i]}; kids=()
        read -r -a kids < "/proc/$node/task/$node/children" || :
        ids+=("${kids[@]}")
        fds=(/proc/"$node"/fd/*)
        tree+="$node:${#fds[@]} "
    done
    tree_count=${#ids[@]}
}

fixture() {
    TMP_DIR=$(mktemp -d /tmp/nolifebar-test.XXXXXXXX)
    helper_pid='' helper_read='' helper_write='' next_process=0 frames=''
    trap fixture_cleanup EXIT
    export TMP_DIR MODULE_CORE_DIR=$CORE RESOURCE_FILE=$TMP_DIR/config FIFO_FILE=$TMP_DIR/out_test CFG_BACKEND=plain
    export PATH=$TMP_DIR/bin:${BROKER%/*}:$TEST_ROOT/bin:$PATH
    mkdir "$TMP_DIR/bin"; : > "$RESOURCE_FILE"; mkfifo "$FIFO_FILE" "$TMP_DIR/in_test"
    coproc IO { exec "$TEST_HELPER"; }
    helper_pid=$IO_PID
    exec {helper_read}<&"${IO[0]}" {helper_write}>&"${IO[1]}"
    # Closing the original coproc descriptors prevents inherited extra writers.
    exec {IO[0]}<&- {IO[1]}>&-
    open_fifo output "$FIFO_FILE"
    open_fifo msg "$TMP_DIR/in_test"
}
fixture_cleanup() {
    local status=$? helper_status=0
    if ((status != 0 && status != 77)) && [[ -n $helper_write && -n $helper_read ]]; then
        local i
        for ((i=1;i<=next_process;i++)); do
            rpc "drain p$i.err" && printf '%s' "$reply" >&2
        done
    fi
    if [[ -n $helper_write ]]; then exec {helper_write}>&-; fi
    if [[ -n $helper_pid ]]; then wait "$helper_pid" || helper_status=$?; fi
    if [[ -n $helper_read ]]; then exec {helper_read}<&-; fi
    if ((helper_status)); then
        printf 'FAIL: helper exited with status %s\n' "$helper_status" >&2
        status=1
    fi
    if ((status != 0 && status != 77)); then
        local file
        for file in "$TMP_DIR"/p*.bash "$TMP_DIR"/log; do
            [[ ! -f $file ]] || { printf '\n--- %s ---\n' "${file##*/}" >&2; cat "$file" >&2; }
        done
    fi
    [[ ! -n ${runtime_dir:-} ]] || rm -rf -- "$runtime_dir"
    rm -rf -- "$TMP_DIR"
    exit "$status"
}
run_tests() {
    local name status failed=0 skipped=0 count=0
    local file=${BASH_SOURCE[1]##*/}
    local green=$'\033[32m' yellow=$'\033[33m' red=$'\033[31m' reset=$'\033[0m'
    if [[ -n ${NO_COLOR:-} ]]; then green='' yellow='' red='' reset=''; fi
    while read -r _ _ name; do
        [[ $name == test_* ]] || continue
        [[ -z ${TEST_FILTER:-} || $name == *"$TEST_FILTER"* ]] || continue
        ((count+=1))
        ( set -e; fixture; "${TEST_SETUP:-:}"; "$name" ) &
        wait "$!"; status=$?
        case $status in
            0) printf '%s  %sOK%s  %s\n' "$file" "$green" "$reset" "$name" ;;
            77) printf '%s  %sSKIP%s  %s\n' "$file" "$yellow" "$reset" "$name"; ((skipped+=1)) ;;
            *) printf '%s  %sFAIL%s  %s\n' "$file" "$red" "$reset" "$name"; ((failed+=1)) ;;
        esac
    done < <(declare -F)
    printf '%s: %s tests, %s failed, %s skipped\n' "$file" "$count" "$failed" "$skipped"
    ((count > 0 && failed == 0))
}
