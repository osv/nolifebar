#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"

# One failure scenario, three triggers. The healthy module must keep rendering.
exercise_failure() {
    export AUDIT_DIR=$TMP_DIR AUDIT_FAILURE=$1
    local config=$TMP_DIR/${TMP_DIR##*/}.rc
    runtime_dir=/tmp/nolifebar--${config##*/}
    cat > "$config" <<'CONFIG'
CFG_MODULES=(probe healthy)
CFG_STATUS_BAR_CMD=("$AUDIT_DIR/backend")
MAIN_format_template() { printf '[{out_probe}|{out_healthy}]\n'; }
CONFIG
    cat > "$TMP_DIR/mod_probe" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$$" >> "$AUDIT_DIR/module-pids"
if [[ "$AUDIT_FAILURE" == missing_dependency ]]; then
    source "$MODULE_CORE_DIR/functions"
    com_util_check_dependencies "__nolifebar_missing_${AUDIT_DIR##*/}"
fi
if [[ "$AUDIT_FAILURE" == event_worker ]]; then
    source "$MODULE_CORE_DIR/functions"
    mod_collect() {
        printf '%s\n' "$BASHPID" >> "$AUDIT_DIR/collector-pids"
        exec sleep 300
    }
    mod_render() {
        printf '%s\n' "$BASHPID" > "$AUDIT_DIR/worker-pid"
        printf 'stale\n'
    }
    com_event_run
fi
sleep 300 &
printf '%s\n' "$!" >> "$AUDIT_DIR/collector-pids"
printf 'stale\n' > "$FIFO_FILE"
printf 'interrupted-record' > "$FIFO_FILE"
wait
SCRIPT
    cat > "$TMP_DIR/mod_healthy" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$AUDIT_DIR/healthy-pid"
printf 'alive\n' > "$FIFO_FILE"
exec sleep 300
SCRIPT
    cat > "$TMP_DIR/backend" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$AUDIT_DIR/backend-pid"
while IFS= read -r line; do
    printf '%s\n' "$line" >> "$AUDIT_DIR/frames"
done
SCRIPT
    chmod +x "$TMP_DIR/mod_probe" "$TMP_DIR/mod_healthy" "$TMP_DIR/backend"
    start_shell <<SCRIPT
exec "\$TEST_BASH" "\$TEST_ROOT/bin/nolifebar-start" "$config" > "\$TMP_DIR/log" 2>&1
SCRIPT
    if [[ $1 == missing_dependency ]]; then
        expect_file "$TMP_DIR/log" 'Missing executables:'
    else
        expect_file "$TMP_DIR/frames" $'[stale|alive]\n'
        if [[ $1 == event_worker ]]; then signal KILL "$(<"$TMP_DIR/worker-pid")"
        else signal USR2 "$(<"$TMP_DIR/module-pids")"; fi
    fi
    expect_file "$TMP_DIR/log" 'module stopped'
    await file_ends "$TMP_DIR/frames" $'[|alive]\n'
    pause 1300 # Longer than the old restart delay.
    local -a modules collectors=() tracked
    mapfile -t modules < "$TMP_DIR/module-pids"
    assert_eq "${#modules[@]}" 1
    assert_fails process_running "${modules[0]}"
    if [[ -f $TMP_DIR/collector-pids ]]; then mapfile -t collectors < "$TMP_DIR/collector-pids"; fi
    local child
    for child in "${collectors[@]}"; do await process_stopped "$child"; done
    local healthy=$(<"$TMP_DIR/healthy-pid") backend=$(<"$TMP_DIR/backend-pid")
    process_running "$healthy"; alive
    stop
    tracked=("${modules[@]}" "${collectors[@]}" "$healthy" "$backend")
    for child in "${tracked[@]}"; do await process_stopped "$child"; done
}
test_crash_clears_without_restart_and_stops_children() { exercise_failure crash; }
test_missing_dependency_stops_without_restart() { exercise_failure missing_dependency; }
test_event_worker_failure_clears_without_restart() { exercise_failure event_worker; }

# A launcher with one idle module, for the restart tests.
idle_launcher_config() {
    config=$TMP_DIR/${TMP_DIR##*/}.rc
    runtime_dir=/tmp/nolifebar--${config##*/}
    cat > "$config" <<CONFIG
CFG_MODULES=(idle)
CFG_STATUS_BAR_CMD=(sh -c 'exec cat > "\$1"' sink "$TMP_DIR/frames")
MAIN_format_template() { printf '[{out_idle}]\n'; }
CONFIG
    cat > "$TMP_DIR/mod_idle" <<'SCRIPT'
#!/usr/bin/env bash
printf 'alive\n' > "$FIFO_FILE"
exec sleep 300
SCRIPT
    chmod +x "$TMP_DIR/mod_idle"
}
start_launcher() {
    start_shell <<SCRIPT
exec "\$TEST_BASH" "\$TEST_ROOT/bin/nolifebar-start" "$config" > "$1" 2>&1
SCRIPT
}

test_leftover_fifos_do_not_block_start() {
    idle_launcher_config
    mkdir -p "$runtime_dir"
    mkfifo "$runtime_dir/out_idle" "$runtime_dir/template.fifo"
    # The PID is alive but belongs to something else, as after PID reuse.
    printf '%s\n' "$BASHPID" > "$runtime_dir/launcher.pid"
    start_launcher "$TMP_DIR/log"
    expect_file "$TMP_DIR/frames" '[alive]'
    assert_file "$runtime_dir/launcher.pid" "$pid"$'\n'
    stop
    assert_absent "$runtime_dir/launcher.pid"
}

test_second_instance_refuses_and_keeps_the_first() {
    idle_launcher_config
    start_launcher "$TMP_DIR/log"
    local first=$pid first_proc=$proc inodes
    expect_file "$TMP_DIR/frames" '[alive]'
    inodes=$(stat -c %i "$runtime_dir/out_idle" "$runtime_dir/template.fifo")

    start_launcher "$TMP_DIR/second-log"
    expect_exit 1
    file_has "$TMP_DIR/second-log" "already running with this config (PID $first"
    assert_eq "$(stat -c %i "$runtime_dir/out_idle" "$runtime_dir/template.fifo")" "$inodes"
    assert_file "$runtime_dir/launcher.pid" "$first"$'\n'
    process_running "$first"

    pid=$first proc=$first_proc
    stop
}

# Real X server, two dzen2 windows stand in for application windows.
window_title() { xprop -id "$1" -f _NET_WM_NAME 8u -set _NET_WM_NAME "$2"; }
activate() { xprop -root -f _NET_ACTIVE_WINDOW 32x -set _NET_ACTIVE_WINDOW "$1"; }
open_window() {
    start_shell <<SCRIPT
exec dzen2 -p -title-name $1 </dev/null
SCRIPT
    await xdotool search --name "^$1\$" > /dev/null
    window=$(xdotool search --name "^$1\$")
}
test_xtitle_follows_the_initial_window_and_survives_destroy() {
    local tool build=${MULTIPLEXER%/*}
    for tool in Xvfb xprop xdotool dzen2; do command -v "$tool" > /dev/null || skip; done
    # Not built when configured with --disable-nolifebar-xtitle.
    grep -q '^nolifebar-xtitle\$' "$build/Makefile" || skip
    make -s -C "$build" nolifebar-xtitle >&2

    start_shell <<'SCRIPT'
exec Xvfb -displayfd 1 -screen 0 320x200x24 -nolisten tcp 2>/dev/null
SCRIPT
    read_line "$proc.out" 10000
    export DISPLAY=:${line%$'\n'}

    local window first other first_pid first_proc
    open_window nlb-first
    first=$window first_pid=$pid first_proc=$proc
    open_window nlb-other
    other=$window
    window_title "$first" first
    window_title "$other" other
    activate "$first"

    start_shell <<SCRIPT
exec "$build/nolifebar-xtitle"
SCRIPT
    local xtitle=$proc
    expect_line "$xtitle.out" $'first\n'
    window_title "$first" changed
    expect_line "$xtitle.out" $'changed\n'

    activate "$other"
    expect_line "$xtitle.out" $'other\n'
    window_title "$first" unseen
    window_title "$other" second
    expect_line "$xtitle.out" $'second\n'

    signal TERM "$first_pid"
    rpc "wait $first_proc 3000"
    activate "$first" # the window no longer exists
    expect_line "$xtitle.out" $'\n'
    activate "$other"
    expect_line "$xtitle.out" $'second\n'
    alive "$xtitle"
}

run_tests
