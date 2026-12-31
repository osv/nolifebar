#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"

start_message_broker() { start_broker --messages "$TMP_DIR/in_test" "$@"; }

# CPU time of the broker in clock ticks, 100 per second.
cpu_ticks() {
    local stat; local -a fields
    stat=$(<"/proc/$pid/stat"); read -r -a fields <<< "${stat##*) }"
    ticks=$((fields[11] + fields[12]))
}
assert_idle() {
    cpu_ticks; local before=$ticks
    pause 250
    cpu_ticks; ((ticks - before < 10)) || fail "broker spins: $((ticks - before)) ticks in 250 ms"
}

test_messages_keep_order_and_never_merge() {
    start_message_broker
    send msg $'1\n1\ncompact now\n$(exit 7)\n1\n'
    local text
    for text in 1 1 'compact now' '$(exit 7)' 1; do respond; expect_event "M$text"; done
    respond; expect_quiet "$proc.out"
}
test_message_framing_drops_bad_lines_and_recovers() {
    start_message_broker; respond
    send msg par; expect_quiet "$proc.out"
    send msg $'t\n\n\n'; expect_event Mpart; respond; expect_quiet "$proc.out"
    local longest long huge
    repeat x 4095 longest; repeat y 4096 long; repeat z 10000 huge
    message "$longest"; expect_event "M$longest"; respond
    send_nul msg bad; send msg $'tail\n'"$long"$'\n'"$huge"$'\nok\n'; expect_event Mok
    respond; expect_quiet "$proc.out"
    drain "$proc.err"; assert_has "$reply" 'bytes dropped'
}
# A full buffer without a newline during a callback.
test_long_line_during_a_busy_callback_does_not_spin() {
    start_message_broker
    local longest; repeat x 4096 longest
    send msg "$longest"; pause 50
    send msg $'\n'; assert_idle
    message ok; respond; expect_event Mok
}
# The yield to data after a message must not strand the next message when
# the data turns out to be a repeated record.
test_message_after_a_message_and_repeated_data() {
    start_message_broker; respond
    source_send $'A\n'; expect_event DA; respond
    message first; expect_event Mfirst
    message second; source_send $'A\n'; pause 30
    respond; expect_event Msecond
}
test_messages_from_several_senders_arrive_whole() {
    start_message_broker; respond
    local i part; repeat x 400 part
    for i in 0 1 2 3 4 5 6 7; do
        ( printf '%s\n' "$i:$part" > "$TMP_DIR/in_test" ) &
    done
    wait "${!}"
    local -a seen=()
    for i in 0 1 2 3 4 5 6 7; do
        rpc "event $proc.out 3000"; [[ $reply == "M"[0-7]":$part" ]] || fail "mixed: ${reply:0:40}"
        seen[${reply:1:1}]=1; respond
    done
    assert_eq "${#seen[@]}" 8
}
# More than the pipe holds while the worker is stuck: the writer must not wait.
test_full_queue_drops_new_messages_and_keeps_the_order() {
    start_message_broker
    local i part; repeat x 997 part
    for ((i=10; i<110; i++)); do send msg "$i:$part"$'\n'; done
    pause 100
    for i in 10 11 12 13; do respond; expect_event "M$i:$part"; done
    respond; expect_quiet "$proc.out"
    drain "$proc.err"; assert_eq "$reply" $'[ERROR] module-broker: message queue is full, new messages are dropped\n'
    message after; expect_event Mafter
}
test_data_advances_under_a_stream_of_messages() {
    start_message_broker
    send msg $'a\nb\nc\n'; source_send $'x\n'; pause 30
    local event
    for event in Ma Dx Mb Mc; do respond; expect_event "$event"; done
}
test_tick_advances_under_a_stream_of_messages() {
    start_idle_broker --messages "$TMP_DIR/in_test" --interval-ms 40
    send msg $'a\nb\nc\n'; pause 80
    respond; expect_event Ma
    pause 80; respond; expect_event T
    pause 80; respond; expect_event Mb
}
# Messages and data both ready all the time: the tick still has its turn.
test_tick_advances_under_messages_and_data_together() {
    start_message_broker --interval-ms 40; respond
    local i seen=''
    for ((i=0; i<9; i++)); do
        message "$i"; source_send "$i"$'\n'; pause 50
        rpc "event $proc.out 3000"; seen+=${reply:0:1}; respond
    done
    assert_has "$seen" T; assert_has "$seen" M; assert_has "$seen" D
}
# No new message or tick after the end of the source, whatever the replies draw.
test_eof_stops_the_module_under_messages_and_ticks() {
    start_message_broker --interval-ms 20
    send msg $'a\nb\nc\n'; respond; expect_event Ma
    close_channel "$proc.source"; pause 50
    respond $'last\n'; expect_event E
    respond; expect_exit 0
    drain output; assert_eq "$reply" $'last\n'
}
test_repeated_bad_messages_are_reported_once() {
    start_message_broker; respond
    local i long; repeat y 5000 long
    for i in 1 2 3; do send_nul msg bad; send msg $'\n'"$long"$'\n'; done
    message ok; expect_event Mok; respond
    send_nul msg bad; send msg $'\n'; message end; expect_event Mend
    drain "$proc.err"
    local -a lines; mapfile -t lines <<< "${reply%$'\n'}"
    assert_eq "${#lines[@]}" 2
}
test_old_click_signals_are_ignored() {
    start_message_broker; respond
    signal USR1; signal USR2; expect_quiet "$proc.out"; alive
    message 1; expect_event M1
    drain "$proc.err"; assert_eq "$reply" ''
}
test_messages_do_not_accumulate_descriptors() {
    start_cached_module
    message 1; expect_frame "initial:1:$pid"$'\n'
    tree_fds; local before=$tree i
    for ((i=0; i<200; i++)); do
        message "$i"; expect_line output "initial:$((i%2)):$pid"$'\n'
    done
    tree_fds; assert_eq "$tree" "$before"
}
test_message_text_reaches_the_hook_as_data() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
text=none
mod_on_action() { text=$1; }
mod_render() { printf '<%s>\n' "$text"; }
com_event_run 0 idle
SCRIPT
    expect_frame $'<none>\n'
    message '  Київ *  $(touch "$TMP_DIR/bad")  '
    expect_frame $'<  Київ *  $(touch "$TMP_DIR/bad")  >\n'
    assert_absent "$TMP_DIR/bad"
}
# A descriptor which only reports EOF is closed, not polled for ever.
test_unusable_message_descriptor_is_dropped() {
    : > "$TMP_DIR/plain"
    start_broker --messages "$TMP_DIR/plain"; assert_idle
    respond; source_send $'A\n'; expect_event DA
    drain "$proc.err"; assert_has "$reply" 'message input closed'
}

# Shared interactive fixture: source records update the cache; clicks flip view.
start_cached_module() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
sample=initial
view=0
mod_collect() { exec cat; }
mod_on_data() { sample=$1; }
mod_on_action() { view=$((1-view)); }
mod_render() { printf '%s:%s:%s\n' "$sample" "$view" "$$"; }
com_event_run
SCRIPT
    expect_frame "initial:0:$pid"$'\n'
}

test_partial_input_and_pending_click_before_ack() {
    start_message_broker
    source_send part; message 1; pause 20
    respond; expect_event M1
    respond $'cached\n'; expect_frame $'cached\n'
    source_send $'ial\n'; expect_event Dpartial
}
test_latest_snapshot_and_click_priority_under_load() {
    start_message_broker
    local records='' i
    for ((i=0;i<1000;i++)); do records+="$i"$'\n'; done
    source_send "$records"; message 2; pause 30
    respond; expect_event M2
    respond; expect_event D999
}
test_slow_fifo_keeps_partial_frame_and_replaces_pending_frame() {
    pipe_size output 4096; start_message_broker
    local first last data value
    repeat A 60000 first; first+=$'\n'
    respond "$first"; pause 30
    for value in B C; do
        source_send "$value"$'\n'; expect_event "D$value"
        repeat "$value" 10000 data; respond "$data"$'\n'
    done
    message 1; expect_event M1; respond
    expect_frame "$first"; expect_frame "$data"$'\n'
    assert_eq "$frames" "$first$data"$'\n'
}
test_bad_records_are_dropped_and_next_record_recovers() {
    start_broker; respond
    local oversized; repeat x 65537 oversized
    send_nul "$proc.source" a
    source_send "bad"$'\n'"$oversized"$'\ngood\n'
    expect_event Dgood
}
test_snapshot_source_accepts_newlines_inside_record() {
    start_broker --nul-source; respond
    send_nul "$proc.source" $'a\tb\tc\nd\te\tf\n'
    expect_event $'Da\tb\tc\nd\te\tf\n'
}
test_timer_wakes_without_polling_or_input() {
    start_idle_broker --messages "$TMP_DIR/in_test" --interval-ms 80; respond
    clock_ms; local started=$clock
    expect_event T; clock_ms; ((clock-started > 40))
    respond; message 1; expect_event M1
}
test_eof_delivers_complete_sample_and_drops_partial_tail() {
    start_broker
    source_send $'complete\npartial'; close_channel "$proc.source"
    respond; expect_event Dcomplete
    respond $'complete\n'; expect_event E
    drain output; assert_eq "$reply" $'complete\n'
    respond; expect_exit 0
}
test_oversized_renderer_reply_fails_without_hanging() {
    start_broker
    local oversized; repeat x 65537 oversized
    respond "$oversized"$'\n' || : # Broker may close stdin before all bytes arrive.
    expect_exit 1
}
test_renderer_incomplete_record_is_error() {
    start_broker; respond 'no newline'; expect_exit 1
    drain "$proc.err"; assert_has "$reply" 'incomplete frame'
}
test_idle_partial_source_clicks_and_stable_processes() {
    start_cached_module
    children; local -a before=("${child_pids[@]}")
    assert_eq "${#before[@]}" 2
    input part
    local view
    for view in 1 0 1; do message 1; expect_frame "initial:$view:$pid"$'\n'; done
    input $'ial\n'; expect_frame "partial:1:$pid"$'\n'
    children; assert_eq "${child_pids[*]}" "${before[*]}"
    stop; assert_children_gone "${before[@]}"
}
test_rapid_clicks_after_updates() {
    start_cached_module
    local i
    for ((i=0;i<500;i++)); do
        input "$i"$'\n'
        expect_line output "$i:$((i%2)):$pid"$'\n'
        message 1
        expect_line output "$i:$((1-i%2)):$pid"$'\n'
    done
}
test_worker_failure_stops_collector_and_broker() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
mod_collect() { exec cat; }
mod_on_data() { :; }
mod_render() { printf '%s\n' "$BASHPID"; }
com_event_run
SCRIPT
    read_line output; local worker=${line%$'\n'}
    [[ $worker != "$pid" ]]
    children; local -a before=("${child_pids[@]}")
    signal KILL "$worker"; expect_exit 1
    assert_children_gone "${before[@]}"
}
test_interrupted_read_with_complete_bytes_and_utf8() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
# Model an interrupted read that already consumed all requested bytes.
read() {
    builtin read "$@"
    local result=$?
    if [[ " $* " == *' -N '* && $result == 0 ]]; then return 138; fi
    return "$result"
}
sample=initial
mod_collect() { exec cat; }
mod_on_data() { sample=$1; }
mod_render() { printf '%s\n' "$sample"; }
com_event_run
SCRIPT
    expect_frame $'initial\n'
    input $'Київ 🐈\n'; expect_frame $'Київ 🐈\n'
    message 1; alive
}
test_click_during_render_does_not_change_inflight_state() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
view=0
mod_collect() { exec cat; }
mod_on_data() { :; }
mod_on_action() { view=$((1-view)); }
mod_render() {
    printf '%s:' "$view"
    printf '%05000d' 0
    if ((view == 0)); then printf '1\n' > "$TMP_DIR/in_test"; fi
    printf ':%s\n' "$view"
}
com_event_run
SCRIPT
    local zeros; repeat 0 5000 zeros
    expect_frame "0:$zeros:0"$'\n'; expect_frame "1:$zeros:1"$'\n'
    assert_eq "$frames" "0:$zeros:0"$'\n'"1:$zeros:1"$'\n'; alive
}
test_snapshot_roundtrip_without_code_evaluation() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
declare -A values=([empty]='' [spaces]=' a b ' [escape]=$'one\ttwo\nthree%0A' [code]='$(touch "$TMP_DIR/bad")')
array=('' ' a ' $'b\nc')
exec {snapshot_fd}< <(com_snapshot_emit values array)
IFS= read -r -d '' snapshot <&$snapshot_fd
values=([stale]=old); array=(old stale)
com_snapshot_read "$snapshot" values array || exit 11
[[ ${values[spaces]} == ' a b ' && ${values[empty]+set} == set && ! ${values[stale]+set} ]] || exit 12
[[ ${values[escape]} == $'one\ttwo\nthree%0A' && ${array[2]} == $'b\nc' && ${#array[@]} == 3 ]] || exit 13
SCRIPT
    expect_exit 0; assert_absent "$TMP_DIR/bad"
}
fifo_opened_by_broker() {
    local fd
    for fd in /proc/"$pid"/fd/*; do
        [[ $(readlink "$fd") != "$FIFO_FILE" ]] || return 0
    done
    return 1
}
test_time_starts_before_fifo_reader_and_keeps_handling_clicks() {
    close_channel output
    start_module time <<'SCRIPT'
mod_init_vars
_com_module_draw_fn=mod_draw_dzen2
mod_loop
SCRIPT
    await fifo_opened_by_broker
    pause 600; alive; message fmt
    open_fifo output "$FIFO_FILE"
    local today; printf -v today '%(%Y-%m-%d)T' -1
    read_line output
    if [[ $line != *"$today"* ]]; then read_line output; fi
    assert_has "$line" "$today"; assert_has "$line" '^ca(1, echo @test fmt)'; alive
}
test_time_toggle_without_waiting_for_timer() {
    start_module time <<'SCRIPT'
mod_init_vars
_com_module_draw_fn=mod_draw_default
mod_loop
SCRIPT
    read_line output; clock_ms; local started=$clock today
    printf -v today '%(%Y-%m-%d)T' -1
    message fmt; read_line output 400; assert_has "$line" "$today"
    clock_ms; ((clock-started < 400))
}
test_cava_frame_and_legacy_renderers_pause_resume() {
    stub pactl <<< 'exit 0'
    stub cava <<'SCRIPT'
printf 'start\n' >> "$TMP_DIR/starts"
if [[ -s $TMP_DIR/cava-pids ]]; then sample='7;0;'; else sample='1;2;'; fi
echo "$BASHPID" >> "$TMP_DIR/cava-pids"
printf '%s\n' "$sample"
exec sleep 30
SCRIPT
    local mode renderer count source_pid expected resumed
    for mode in frame legacy text; do
        : > "$TMP_DIR/cava-pids"
        expected="$mode:1,2"
        resumed="$mode:7,0"
        case $mode in
            frame) renderer="MOD_CAVA_draw_frame_plain() { printf 'frame:%s\\n' \"\$1\"; }" ;;
            legacy) renderer="MOD_CAVA_draw_plain() { while IFS= read -r line; do printf 'legacy:%s\\n' \"\$line\"; done; }" ;;
            text) renderer=''; expected='▂▃'; resumed='█▁' ;;
        esac
        start_module cava_out <<SCRIPT
$renderer
MOD_NAME=MOD_CAVA
CFG_HEIGHT=9
mod_init_vars
write_config() { : > "\$1"; }
c_fn_create_file=write_config
mod_loop
SCRIPT
        expect_frame "$expected"$'\n'
        source_pid=$(tail -n 1 "$TMP_DIR/cava-pids")
        message pause; await process_gone "$source_pid"
        count=$(wc -l < "$TMP_DIR/starts"); pause 50
        assert_eq "$(wc -l < "$TMP_DIR/starts")" "$count"
        message pause; await file_line_count "$TMP_DIR/starts" "$((count+1))"
        expect_frame "$resumed"$'\n'
        stop
        drain output
    done
}
file_line_count() { [[ -f $1 ]] && [[ $(wc -l < "$1") == "$2" ]]; }
test_source_control_reaches_enabled_line_collector() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
c_source_control=1
mod_collect() {
    trap ':' USR2
    printf 'sample\n'
    local value
    while true; do
        value=''
        IFS= read -r -N 1 -u "$_com_event_wait_fd" value || :
        [[ -z $value ]] || printf '%s\n' "$value" >> "$TMP_DIR/controls"
    done
}
state=0
mod_on_data() { :; }
mod_on_action() { state=$((1-state)); com_event_send_source_control "$state"; }
mod_render() { printf 'ready\n'; }
com_event_run
SCRIPT
    expect_frame $'ready\n'
    message 1; expect_file_eq "$TMP_DIR/controls" $'1\n'
    message 1; expect_file_eq "$TMP_DIR/controls" $'1\n0\n'; alive
}
test_source_control_rejects_modes_without_control_channel() {
    local mode
    for mode in '0 snapshot' '1000 timer' '0 idle'; do
        start_shell <<SCRIPT
source "\$MODULE_CORE_DIR/functions"
mod_collect() { com_event_collect_wait 30; }
mod_on_action() { com_event_send_source_control 1; }
mod_render() { printf 'ready\n'; }
com_event_run $mode
SCRIPT
        expect_frame $'ready\n'; message 1
        rpc "wait $proc 3000"; [[ $reply != 0 ]]
        drain "$proc.err"; assert_has "$reply" 'invalid source control command or mode'
    done
    start_shell <<'SCRIPT'
exec "$BROKER" --output "$FIFO_FILE" --idle --source-control
SCRIPT
    expect_exit 2
    drain "$proc.err"; assert_has "$reply" 'source control requires a line collector'
}
test_cpu_sampler_is_separate_and_click_reuses_complete_sample() {
    start_module cpu_bars <<'SCRIPT'
mod_init_vars
c_adaptive_bars=0
c_interval=.02
counter=0
cpu_bars_get_cpu_stats() {
    counter=$((counter + 1))
    local -n result=$1
    result=("cpu $((counter*10)) 0 0 $((counter*90)) 0 0 0 0 0 0")
    printf '%s\n' "$BASHPID" > "$TMP_DIR/sampler-pid"
}
render() { printf 'cpu:%s:%s\n' "$3" "$g_cpu_bars_show_total_only"; }
_com_module_draw_fn=render
mod_loop
SCRIPT
    expect_frame $'cpu:10:0\n'
    [[ $(<"$TMP_DIR/sampler-pid") != "$pid" ]]
    message view; expect_frame $'cpu:10:1\n'
}
test_network_history_is_complete_when_rendering_skips_samples() {
    stub awk <<< 'exit 0'
    start_module network <<'SCRIPT'
mod_init_vars
c_interval=1
c_history_size=5
c_ping_interval=0
c_monitor_ssid_enable=0
c_check_torrent_lock_file=''
mod_init_draw
counter=0
# 10 and 20 KB in every second
network_get_traffic() { local -n r=$1 t=$2; r=10240 t=20480; }
com_util_get_uptime() { local -n u=$1; counter=$((counter+100)); u=$counter; }
network_get_wireless_interface_and_signal() { return 0; }
com_event_collect_wait() { IFS= read -r -t .01 -u "$delay_fd" unused || :; }
exec {delay_fd}<> <(:)
render() {
    # Slow renderer forces coalescing, while history stays in the collector.
    IFS= read -r -t .06 -u "$delay_fd" unused || :
    printf 'history:%s:%s\n' "${g_network_rx_history_values[*]}" "${g_network_metric_values[rx_60]}"
}
_com_module_draw_fn=render
mod_loop
SCRIPT
    expect_frame $'history:10 10 10 10 10:10\n'
    message view; alive
}
test_nvidia_selects_gpu_before_broker_coalesces_records() {
    stub nvidia-smi <<'SCRIPT'
[[ $1 == -i && $2 == 3 ]] || exit 13
printf '3, GPU, 10, 24.15, 100, 60, 40, 10, 50, 0, 0, 100, 200\n'
exec sleep 30
SCRIPT
    start_module nvidia <<'SCRIPT'
mod_init_vars
c_gpu_index=3
render() { printf 'gpu:%s:%s\n' "${g_nvidia_metric_values[power.draw]:-none}" "$g_nvidia_dzen2_show_short_metric"; }
_com_module_draw_fn=render
mod_loop
SCRIPT
    expect_frame $'gpu:24:1\n'; message view; expect_frame $'gpu:24:0\n'
}
# Start the CAVA collector alone; the test writes commands to its control channel
# and signals it as the broker does.
start_cava_collector() {
    stub cava <<'SCRIPT'
echo "$BASHPID" >> "$TMP_DIR/cava-pids"
exec sleep 30
SCRIPT
    mkfifo "$TMP_DIR/control"
    exec {control_fd}<>"$TMP_DIR/control"
    {
        cat <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
source "$MODULE_CORE_DIR/sc.functions"
g_shared_cava_frame_mode=1
g_shared_cava_config_file=$TMP_DIR/cava.conf
write_config() { : > "$1"; }
c_fn_create_file=write_config
exec {_com_event_wait_fd}<>"$TMP_DIR/control"
SCRIPT
        cat
        printf 'mod_collect\n'
    } > "$TMP_DIR/collector.bash"
    start_shell < "$TMP_DIR/collector.bash"
}
running_cavas() {
    local id count=0
    while read -r id; do ! process_running "$id" || count=$((count+1)); done < "$TMP_DIR/cava-pids"
    [[ $count == "$1" ]]
}
# The pause command and its signal arrive right before the wait.
test_cava_command_before_wait_is_not_lost() {
    start_cava_collector <<'SCRIPT'
wait() {
    if [[ -z ${sending:-} && $1 == "$g_shared_cava_pid" ]]; then
        sending=1
        until [[ -s $TMP_DIR/cava-pids ]]; do sleep .01; done
        printf 1 >&$_com_event_wait_fd
        kill -USR2 $BASHPID
        : > "$TMP_DIR/sent" # the handler has run by now
    fi
    builtin wait "$@"
}
SCRIPT
    await test -e "$TMP_DIR/sent"
    await running_cavas 0
    printf 0 >&$control_fd; signal USR2
    await file_line_count "$TMP_DIR/cava-pids" 2
    alive; stop
    await running_cavas 0
}
# The count passes through the expected value while commands are still queued,
# so also require an empty channel. Commands alternate: before the last one is
# applied the count differs.
cava_settled() { ! read -r -t 0 -u "$control_fd" && running_cavas "$1"; }
test_cava_survives_rapid_pause_and_resume() {
    start_cava_collector <<< ''
    await test -s "$TMP_DIR/cava-pids"
    local batch i value paused=0
    for ((batch=0; batch<10; batch++)); do
        # 25 or 26 commands, so batches end paused and running in turn.
        for ((i=0; i<25+batch%2; i++)); do
            paused=$((1-paused))
            printf '%s' "$paused" >&$control_fd; signal USR2
            ((i%3)) || pause "$((i%7))"
        done
        await cava_settled "$((1-paused))"; alive
    done
    stop
    await running_cavas 0
}
test_invalid_collector_interval_stops_module() {
    local interval
    for interval in 2s '' 0; do
        : > "$TMP_DIR/samples"
        start_shell <<SCRIPT
source "\$MODULE_CORE_DIR/functions"
c_interval='$interval'
mod_collect() {
    local -A data=([x]=1)
    while true; do
        echo >> "\$TMP_DIR/samples"
        com_snapshot_emit data
        com_event_collect_wait "\$c_interval"
    done
}
mod_on_data() { :; }
mod_render() { :; }
com_event_run 0 snapshot
SCRIPT
        rpc "wait $proc 3000"; [[ $reply != 0 ]]
        drain "$proc.err"; assert_has "$reply" "com_event_collect_wait: invalid interval '$interval'"
        assert_eq "$(wc -l < "$TMP_DIR/samples")" 1
    done
}
test_cava_failure_does_not_restart() {
    stub pactl <<< 'exit 0'
    stub cava <<'SCRIPT'
printf 'start\n' >> "$TMP_DIR/starts"; exit 9
SCRIPT
    start_module cava_out <<'SCRIPT'
MOD_NAME=MOD_CAVA
mod_init_vars
write_config() { : > "$1"; }
c_fn_create_file=write_config
MOD_CAVA_draw_frame_plain() { printf '%s\n' "$1"; }
mod_loop
SCRIPT
    expect_exit 1; assert_file "$TMP_DIR/starts" $'start\n'
}
test_collector_exit_terminates_module_without_restart() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
mod_collect() { printf 'start\n' >> "$TMP_DIR/starts"; return 17; }
mod_on_data() { :; }
mod_render() { :; }
com_event_run
SCRIPT
    expect_exit 1; assert_file "$TMP_DIR/starts" $'start\n'
    drain "$proc.err"; assert_has "$reply" 'no restart'
}
# The broker exits on the reply to EOF without waiting for the worker, so the
# reason must be logged before it. The source succeeds to keep the broker silent.
test_collector_end_is_logged_before_broker_exits() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
exec {delay_fd}<> <(:)
com_log_error() {
    IFS= read -r -t .5 -u "$delay_fd" unused || :
    printf '[ERROR] %s\n' "$*" >&2
}
mod_collect() { :; }
mod_on_data() { :; }
mod_render() { :; }
com_event_run
SCRIPT
    expect_exit 1
    drain "$proc.err"; assert_has "$reply" 'collector ended; module stopped (no restart)'
}
test_duplicate_data_and_replaced_pending_snapshot() {
    start_message_broker; respond
    source_send $'A\n'; expect_event DA
    source_send $'B\nA\n'; pause 30
    respond $'A\n'; expect_quiet "$proc.out" 50
    message 1; expect_event M1; respond $'A\n'
    expect_frame $'A\n'; pause 30
    drain output; assert_eq "$frames$reply" $'A\n'
}
test_disable_deduplication_delivers_each_sample() {
    start_broker --no-deduplicate-data; respond
    local i
    for i in 1 2 3; do source_send $'A\n'; expect_event DA; respond; done
}
test_repeated_partial_frame_cancels_obsolete_pending() {
    pipe_size output 4096; start_broker
    local first; repeat A 60000 first; first+=$'\n'
    respond "$first"; pause 30
    source_send $'B\n'; expect_event DB; respond $'B\n'; pause 30
    source_send $'A\n'; expect_event DA; respond "$first"; pause 30
    expect_frame "$first"; pause 30; drain output
    assert_eq "$frames$reply" "$first"
}
test_dynamic_timer_can_be_disabled_in_idle_mode() {
    start_idle_broker --messages "$TMP_DIR/in_test" --idle
    send_nul "$proc.in" T30; respond; expect_event T
    send_nul "$proc.in" T0; respond; expect_quiet "$proc.out" 100
    message 2; expect_event M2
}
test_snapshot_bytes_sorting_bounds_and_atomic_rejection() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
declare -A values=([z]='Київ 🐈' [a]=$' :,%\t\n\\*?' ['odd key:[]']='value')
array=('' ' a ')
exec {fd}< <(com_snapshot_emit values array)
IFS= read -r -d '' snapshot <&$fd
values=([a]=$' :,%\t\n\\*?' ['odd key:[]']='value' [z]='Київ 🐈')
exec {fd2}< <(com_snapshot_emit values array)
IFS= read -r -d '' same <&$fd2
[[ $snapshot == "$same" ]] || exit 10
values=([old]=unchanged)
com_snapshot_read "${snapshot%?}" values array && exit 11
[[ ${values[old]} == unchanged ]] || exit 12
com_snapshot_read "$snapshot" values array || exit 13
[[ ${values[z]} == 'Київ 🐈' && ${values['odd key:[]']} == value && ${array[0]+set} ]] || exit 14
values=([old]=unchanged) array=(kept) checked=0
# A shell error inside the codec would leave the loop early, so count the cases.
for bad in "${snapshot}x" 'values k 1 1 99999 :xoops' 'values k 2 1 1 :xa' 'values k 1 0 1 array - 0 :a' \
    'values k 1 1 09 array - 0 :xaaaaaaaaa' 'values - 0 array - 0 :' 'values k 0 :' \
    'values k 0 array - 0 extra - 0 :' 'values k 0 array k 1 1 1 :xa' 'values k 0 values k 0 :' \
    'values k 0 array k 1 19 1 :a[$(>$TMP_DIR/bad)]v'; do
    com_snapshot_read "$bad" values array 2>/dev/null && exit 15
    [[ ${values[old]} == unchanged && ${#values[@]} == 1 && ${array[*]} == kept ]] || exit 16
    ((++checked))
done
((checked == 11)) || exit 25
[[ ! -e $TMP_DIR/bad ]] || exit 20
# Arrays are matched by name; a bad name must not reach any assignment.
com_snapshot_read 'array - 1 1 values k 1 1 1 :xky' values array || exit 26
[[ ${array[*]} == x && ${values[k]} == y && ${#values[@]} == 1 ]] || exit 27
com_snapshot_read 'array - 1 1 bad-name - 1 1 :12' array bad-name && exit 28
[[ ${array[*]} == x ]] || exit 29
# Names used by the codec itself are refused instead of being lost.
_read_data=(old) _emit_data=(old) other=(old)
com_snapshot_read '_read_data - 1 1 other - 1 1 :xy' _read_data other && exit 30
com_snapshot_emit _emit_data >/dev/null && exit 31
com_snapshot_emit bad-name >/dev/null && exit 37
[[ ${_read_data[*]} == old && ${other[*]} == old ]] || exit 32
# nocasematch must not turn an indexed array "a" into a dictionary "A".
(
    shopt -s nocasematch
    plain=(x)
    exec {fd6}< <(com_snapshot_emit plain)
    IFS= read -r -d '' plain_record <&$fd6 || exit 38
    [[ $plain_record == 'plain - '* ]] || exit 39
    plain=()
    com_snapshot_read "$plain_record" plain && [[ ${plain[0]} == x ]] || exit 40
    com_snapshot_read 'plain k 1 3 1 :2+2x' plain && exit 41
    [[ ${plain[*]} == x ]] || exit 42
) || exit $?
# A caller with set -e survives empty values at the start of a record.
(
    set -e
    lead=('' x) words=()
    declare -A blank=([k]='')
    exec {fd7}< <(com_snapshot_emit lead words blank)
    IFS= read -r -d '' lead_record <&$fd7
    com_snapshot_read "$lead_record" lead words blank
    com_snapshot_read 'lead - 2 0 1 :x' lead
    [[ ${#lead[@]} == 2 ]]
) || exit 43
# Empty arrays under set -u, also in a cut off record.
(
    set -u
    nothing=() named=()
    exec {fd5}< <(com_snapshot_emit nothing)
    IFS= read -r -d '' empty_record <&$fd5 || exit 33
    com_snapshot_read "$empty_record" nothing || exit 34
    com_snapshot_read 'nothing - :' nothing && exit 35
    com_snapshot_read 'nothing - 2 1 :x' nothing && exit 36
    exit 0
) || exit $?
# Empty containers, trailing empty values, gaps in indexes, control bytes.
declare -A none=() dict=([u]=$'p\037q' [e]='' ['*']='[a-z]' ['@']=x)
empty=() tail=(a '' '') sparse=([0]=a [3]=$'\037' [10]='')
exec {fd4}< <(com_snapshot_emit none empty tail sparse dict)
IFS= read -r -d '' record <&$fd4
expected=$(declare -p none empty tail sparse dict)
none=([x]=1) empty=(x) tail=() sparse=(x y) dict=([old]=1)
com_snapshot_read "$record" none empty tail sparse dict || exit 21
[[ $(declare -p none empty tail sparse dict) == "$expected" ]] || exit 22
before=$(declare -p none empty tail sparse dict)
for ((i=0; i<${#record}; i++)); do
    com_snapshot_read "${record:0:i}" none empty tail sparse dict && exit 23
done
[[ $(declare -p none empty tail sparse dict) == "$before" ]] || exit 24
# The exact 65536-byte envelope includes names/counts/keys/length fields.
values=([x]='')
printf -v 'values[x]' '%065515d' 0
exec {fd3}< <(com_snapshot_emit values)
IFS= read -r -d '' boundary <&$fd3
LC_ALL=C
[[ ${#boundary} == 65536 ]] || exit 17
com_snapshot_read "$boundary" values || exit 18
values[x]+=x
com_snapshot_emit values && exit 19
exit 0
SCRIPT
    expect_exit 0 '' 5000
}
test_collector_wait_and_auxiliary_channels_keep_fds_stable() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
declare -A data=([counter]=0 [aux]=none)
auxiliary() {
    local -A aux=([value]=0)
    while :; do
        aux[value]=$((aux[value]+1))
        com_snapshot_emit aux
        com_event_collect_wait .007 || return 1
    done
}
mod_collectors_init() { com_event_register_collector auxiliary; }
mod_collect_on_aux() {
    local -A aux
    com_snapshot_read "$1" aux || return 1
    data[aux]=${aux[value]}
}
mod_collect() {
    while :; do
        data[counter]=$((data[counter]+1))
        com_snapshot_emit data
        com_event_collect_wait .005 || return 1
    done
}
mod_on_data() { com_snapshot_read "$1" data; }
mod_render() { printf '%s:%s\n' "${data[counter]}" "${data[aux]}"; }
com_event_run 0 snapshot
SCRIPT
    expect_counter 10
    tree_fds; local before=$tree; assert_eq "$tree_count" 4
    expect_counter 200
    tree_fds; assert_eq "$tree" "$before"
    assert_lacks "$line" ':none'
}
expect_counter() {
    local deadline=$(( ${EPOCHREALTIME/./} + 3000000 ))
    while :; do
        read_line output
        [[ $line != "$1:"* ]] || break
        (( ${EPOCHREALTIME/./} < deadline )) || { fail "missing counter $1"; return 1; }
    done
}
test_keyboard_only_publishes_complete_blocks() {
    stub nolifebar-kbd <<< 'exec cat'
    start_module xkbd <<'SCRIPT'
mod_init_vars
_com_module_draw_fn=mod_draw_default
mod_loop
SCRIPT
    input $'Layout: English\nCaps Lock: OFF\n'; expect_quiet output 50
    input $'Num Lock: OFF\n\n'; expect_frame $'Eng\n'
    input $'Layout: Українська\nCaps Lock: ON\nNum Lock: OFF\n\n'; expect_frame $'Укр Caps Lock \n'
}
test_xmonad_follows_properties_with_one_source() {
    export LC_ALL=C.utf8 LANGUAGE=uk:ru
    stub xprop <<'SCRIPT'
[[ $LC_ALL == C ]] || exit 11
# -f must name every property: it creates atoms xmonad has not published yet.
for name in LAYOUT POSITION HIDDEN FLOAT KEY_PREFIX KEY_HINTS; do
    [[ " $* " == *" -f _XMONAD_LOG_$name 8u "* ]] || exit 12
done
[[ $* == '-spy -root -notype '*' _XMONAD_LOG_LAYOUT _XMONAD_LOG_POSITION _XMONAD_LOG_HIDDEN _XMONAD_LOG_FLOAT _XMONAD_LOG_KEY_PREFIX _XMONAD_LOG_KEY_HINTS' ]] || exit 13
exec cat
SCRIPT
    start_module xmonad <<'SCRIPT'
mod_init_vars
_com_module_draw_fn=mod_draw_default
mod_loop
SCRIPT
    expect_quiet output 50
    input $'_XMONAD_LOG_LAYOUT:  not found.\n'; expect_frame $'\n'
    children; local -a before=("${child_pids[@]}")
    # Coalesced updates still carry the complete state.
    input $'_XMONAD_LOG_LAYOUT = "Mirror Tall"\n_XMONAD_LOG_POSITION = "2/7"\n_XMONAD_LOG_HIDDEN = \n'
    expect_frame $'Mirror Tall 2/7\n'
    input $'_XMONAD_LOG_KEY_PREFIX = "M-x"\n'; expect_frame $'Mirror Tall 2/7 M-x\n'
    input $'_XMONAD_LOG_KEY_PREFIX = \n'; expect_frame $'Mirror Tall 2/7\n'
    children; assert_eq "${child_pids[*]}" "${before[*]}"
    close_channel "$proc.in"; expect_exit 1
    assert_children_gone "${before[@]}"
}
test_xmonad_hints_window_follows_the_prefix() {
    stub xprop <<< 'exec cat'
    stub nolifebar-replacer <<< 'exec cat'
    # Like dzen2 and lemonbar: exits at the end of its input. Its stdout must not
    # reach the frame channel.
    stub hints-window <<'SCRIPT'
printf 'open %s\n' "$*" >> "$TMP_DIR/window"
echo 'window output'
while IFS= read -r line; do printf '%s\n' "$line" >> "$TMP_DIR/window"; done
echo closed >> "$TMP_DIR/window"
SCRIPT
    start_module xmonad <<'SCRIPT'
CFG_BACKEND=plain MOD_NAME=MOD_XMONAD
mod_init_vars
c_hints_cmd=(hints-window -x 1)
mod_init_draw
_com_module_draw_fn=mod_draw_default
mod_loop
SCRIPT
    # Without hints there is only the prefix.
    input $'_XMONAD_LOG_KEY_PREFIX = "M-x"\n'; expect_frame $'M-x\n'
    input $'_XMONAD_LOG_KEY_PREFIX = \n'; expect_frame $'\n'
    input $'_XMONAD_LOG_KEY_HINTS = "t\\tTerm\\ng\\tGrid"\n'; pause 50
    [[ ! -e $TMP_DIR/window ]] || fail 'window without a prefix'
    input $'_XMONAD_LOG_KEY_PREFIX = "M-x"\n'; expect_frame $'M-x\n'
    expect_file_eq "$TMP_DIR/window" $'open -x 1\nM-x: t Term | g Grid\n'
    # Other updates keep the window.
    input $'_XMONAD_LOG_LAYOUT = "tall"\n'; expect_frame $'tall M-x\n'
    input $'_XMONAD_LOG_KEY_PREFIX = \n'; expect_frame $'tall\n'
    expect_file_eq "$TMP_DIR/window" $'open -x 1\nM-x: t Term | g Grid\nclosed\n'
    # A window which is still open goes away with the module.
    input $'_XMONAD_LOG_KEY_PREFIX = "M-e"\n'; expect_frame $'tall M-e\n'
    expect_file "$TMP_DIR/window" 'M-e: t Term'
    children; local -a before=("${child_pids[@]}")
    close_channel "$proc.in"; expect_exit 1
    assert_children_gone "${before[@]}"
}
test_xmonad_survives_a_failed_hints_window() {
    stub xprop <<< 'exec cat'
    stub nolifebar-replacer <<< 'exit 1'
    stub hints-window <<< 'exit 1'
    start_module xmonad <<'SCRIPT'
CFG_BACKEND=plain MOD_NAME=MOD_XMONAD
MOD_XMONAD_draw_hints() { local i; for i in {1..300}; do printf '%01000d\n' 0; done; return 3; }
mod_init_vars
c_hints_cmd=(hints-window)
mod_init_draw
_com_module_draw_fn=mod_draw_default
mod_loop
SCRIPT
    input $'_XMONAD_LOG_KEY_HINTS = "t\\tTerm"\n_XMONAD_LOG_KEY_PREFIX = "M-x"\n'; expect_frame $'M-x\n'
    input $'_XMONAD_LOG_KEY_PREFIX = \n'; expect_frame $'\n'
    alive
}
test_openvpn_five_blinks_and_timer_stops() {
    stub systemctl <<< 'echo active'; stub journalctl <<< 'exec cat'
    start_module openvpn <<'SCRIPT'
mod_init_vars
c_services=(office)
render() { printf 'blink:%s\n' "${g_openvpn_blink_steps:-0}"; }
_com_module_draw_fn=render
mod_loop
SCRIPT
    local i
    for ((i=9;i>=0;i--)); do expect_line output "blink:$i"$'\n'; done
    expect_quiet output 300
}
test_auxiliary_wait_survives_source_stdin_redirection() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
declare -A data=([value]=0)
auxiliary() {
    local -A auxiliary_data=([value]=0)
    while IFS= read -r line; do
        com_event_collect_wait .01 || return 1
        auxiliary_data[value]=$line
        com_snapshot_emit auxiliary_data
    done < <(printf '1\n2\n'; exec sleep 30)
}
mod_collectors_init() { com_event_register_collector auxiliary; }
mod_collect_on_aux() {
    local -A auxiliary_data
    com_snapshot_read "$1" auxiliary_data || return 1
    data[value]=${auxiliary_data[value]}
}
mod_collect() {
    while :; do
        com_event_collect_wait .01 || return 1
        com_snapshot_emit data
    done
}
mod_on_data() { com_snapshot_read "$1" data; }
mod_render() { printf 'aux:%s\n' "${data[value]}"; }
com_event_run 0 snapshot
SCRIPT
    expect_frame $'aux:2\n'; alive
}
test_workspaces_keep_unfinished_block_private() {
    stub nolifebar-xworkspaces <<< 'exec cat'
    start_module xworkspaces <<'SCRIPT'
mod_init_vars
render() { printf 'ws:%s\n' "${g_xworkspaces_names[*]}"; }
_com_module_draw_fn=render
mod_loop
SCRIPT
    expect_frame $'ws:\n'
    input $'0 A - 1 First workspace\n'; expect_quiet output 30
    input $'1 - U 2 Second workspace\n\n'; expect_frame $'ws:First workspace Second workspace\n'
}
test_auxiliary_eof_stops_module_and_all_children() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
auxiliary() { com_event_collect_wait .05; }
mod_collectors_init() { com_event_register_collector auxiliary; }
mod_collect() { while :; do com_event_collect_wait .01 || return 1; done; }
mod_render() { :; }
com_event_run 0 snapshot
SCRIPT
    expect_exit 1
    drain "$proc.err"; assert_has "$reply" 'auxiliary collector ended; no restart'
}

run_tests
