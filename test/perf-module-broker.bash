#!/usr/bin/env bash
# Synthetic transport benchmark. Source acquisition is deliberately excluded.
set -e
source "${BASH_SOURCE[0]%/*}/testlib.bash"
root=$TEST_ROOT samples=100 snapshot=false
while (($#)); do
    case $1 in
        --root) root=$2; shift 2;;
        --samples) samples=$2; shift 2;;
        --snapshot) snapshot=true; shift;;
        *) printf 'usage: %s [--root CHECKOUT] [--samples N] [--snapshot]\n' "$0" >&2; exit 2;;
    esac
done
[[ $samples =~ ^[0-9]+$ && $samples -gt 0 ]] || { fail 'samples must be positive'; exit 2; }
command -v strace >/dev/null || { fail 'strace unavailable; no syscall measurements'; exit 1; }
probe_log=$(mktemp /tmp/nolifebar-ptrace.XXXXXXXX)
if ! strace -o /dev/null true 2>"$probe_log"; then
    printf 'ptrace unavailable; no syscall measurements: ' >&2
    cat "$probe_log" >&2; rm "$probe_log"; exit 1
fi
rm "$probe_log"
export MODULE_BROKER_BIN=$root/bin/nolifebar-module-broker
export BROKER=$MODULE_BROKER_BIN
fixture
export MODULE_CORE_DIR=$root/lib/nolifebar PATH=$root/bin:$PATH
pipe_size output 4096
cat > "$TMP_DIR/benchmark.bash" <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
printf '%s' "$$" > "$TMP_DIR/pid"
sample=initial; clicks=0
mod_collect() { exec cat; }
mod_on_data() { sample=$1; }
mod_on_action() { clicks=$((clicks+1)); }
mod_render() { printf '%s:%s\n' "$sample" "$clicks"; }
com_event_run
SCRIPT
if $snapshot; then
    cat > "$TMP_DIR/benchmark.bash" <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
printf '%s' "$$" > "$TMP_DIR/pid"
sample=initial; clicks=0
declare -A values=([sample]=initial)
mod_collect() { while IFS= read -r line; do values[sample]=$line; com_snapshot_emit values; done; }
mod_on_data() { com_snapshot_read "$1" values || return 1; sample=${values[sample]}; }
mod_on_action() { clicks=$((clicks+1)); }
mod_render() { printf '%s:%s\n' "$sample" "$clicks"; }
com_event_run 0 snapshot
SCRIPT
fi
start_shell <<'SCRIPT'
exec strace -f -ttt -o "$TMP_DIR/trace" \
    -e trace=process,openat,pipe,pipe2,dup,dup2,dup3,fcntl,close,unlink \
    "$TEST_BASH" "$TMP_DIR/benchmark.bash"
SCRIPT
expect_frame $'initial:0\n'
local_pid=$(<"$TMP_DIR/pid"); pid=$local_pid
resources() {
    tree_fds
    local pair total=0
    for pair in $tree; do total=$((total+${pair#*:})); done
    resources_json="{\"processes\":$tree_count,\"fds\":$total}"
}
resources; before=$resources_json
started=$EPOCHREALTIME
pause 100
for scenario in repeat change burst slow; do
    for ((i=0;i<samples;i++)); do
        if [[ $scenario == repeat ]]; then value=same; else value=$scenario-$i; fi
        if [[ $scenario == slow ]]; then repeat x 6000 padding; value+=:$padding; fi
        input "$value"$'\n'
        if [[ $scenario == repeat || $scenario == change ]]; then pause 2; drain output; fi
    done
    if [[ $scenario == slow ]]; then pause 100; fi
    drain output
 done
# Wait until no output arrives for 50 ms, with an overall deadline.
deadline=$(( ${EPOCHREALTIME/./} + 3000000 ))
while :; do
    pause 50; drain output
    [[ -n $reply ]] || break
    (( ${EPOCHREALTIME/./} < deadline )) || { fail 'output did not settle'; exit 1; }
done
# A checkout from before the message FIFO takes clicks by signal.
if grep -q -- --messages "$root/lib/nolifebar/events"; then
    click() { message 1; }
else
    click() { signal USR1 "$local_pid"; }
fi
latencies=()
for ((i=1;i<=10;i++)); do
    rpc clock-us; tick=$reply
    click
    read_line output; [[ $line == *":$i"$'\n' ]]
    rpc clock-us; latencies+=("$((reply-tick))")
done
ended=$EPOCHREALTIME
resources; after=$resources_json
signal TERM "$local_pid"
rpc "wait $proc 5000"; [[ $reply == 0 || $reply == 143 ]]
mapfile -t sorted < <(printf '%s\n' "${latencies[@]}" | sort -n)
printf '{"samples_per_scenario":%s,"snapshot":%s,"resources_before":%s,"resources_after":%s,"click_ms":{"min":%.3f,"p50":%.3f,"max":%.3f},"steady_syscalls":{' \
    "$samples" "$snapshot" "$before" "$after" \
    "${sorted[0]}e-3" "${sorted[5]}e-3" "${sorted[9]}e-3"
awk -v start="$started" -v end="$ended" '
    $2+0 >= start && $2+0 <= end && $3 ~ /\(/ {
        name=$3; sub(/\(.*/, "", name); counts[name]++
    }
    END {
        n=split("clone clone3 fork vfork execve openat pipe pipe2 dup dup2 dup3 fcntl close unlink", names, " ")
        for(i=1;i<=n;i++) printf "%s\"%s\":%d", (i>1 ? "," : ""), names[i], counts[names[i]]
    }
' "$TMP_DIR/trace"
printf '}}\n'
