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

# A launcher with three modules on the message protocol. echo shows its last
# message, hung never returns from it, dead is not running. The bar stub copies
# frames to a file and prints what the test writes to "clicks", as clicks of dzen2
# or lemonbar do.
panel_launcher_config() {
    export AUDIT_DIR=$TMP_DIR CFG_TEST_BACKEND=${1:-dzen2}
    config=$TMP_DIR/${TMP_DIR##*/}.rc
    runtime_dir=/tmp/nolifebar--${config##*/}
    mkfifo "$TMP_DIR/clicks"
    open_fifo clicks "$TMP_DIR/clicks"
    cat > "$config" <<'CONFIG'
CFG_BACKEND=$CFG_TEST_BACKEND
CFG_MODULES=(echo hung dead)
if [[ $CFG_BACKEND == lemonbar ]]; then
    CFG_STATUS_BAR_CMD=(com_lemonbar_start)
else
    CFG_STATUS_BAR_CMD=("$AUDIT_DIR/bin/test-bar")
fi
mode=full
MAIN_format_template() {
    printf '<%s>\n' "$1" >> "$AUDIT_DIR/template-args"
    [[ $1 != boom ]] || return 1
    [[ -z $1 ]] || mode=$1
    printf '[%s|{out_echo}]\n' "$mode"
}
CONFIG
    cat > "$TMP_DIR/mod_echo" <<'SCRIPT'
#!/usr/bin/env bash
source "$MODULE_CORE_DIR/functions"
got=none
# "relay" sends on through the panel, as a module of a user may do.
mod_on_action() {
    if [[ $1 == relay ]]; then com_msg_send echo relayed; else got=$1; fi
}
mod_render() { printf '%s\n' "$got"; }
com_event_run 0 idle
SCRIPT
    cat > "$TMP_DIR/mod_hung" <<'SCRIPT'
#!/usr/bin/env bash
source "$MODULE_CORE_DIR/functions"
mod_on_action() { exec sleep 300; }
mod_render() { printf 'hung\n'; }
com_event_run 0 idle
SCRIPT
    printf '#!/usr/bin/env bash\nexit 3\n' > "$TMP_DIR/mod_dead"
    stub test-bar <<'SCRIPT'
printf '%s\n' "$$" > "$AUDIT_DIR/bar-pid"
exec 3<&0
cat <&3 >> "$AUDIT_DIR/frames" &
exec cat <> "$AUDIT_DIR/clicks"
SCRIPT
    stub lemonbar < "$TMP_DIR/bin/test-bar"
    chmod +x "$TMP_DIR"/mod_*
}
click() { send clicks "$1"$'\n'; }
# The external way in, as a WM hotkey does it.
external() { printf '%s\n' "$1" 1<> "$runtime_dir/in_panel"; }
expect_shown() { expect_file "$TMP_DIR/frames" "$1"$'\n'; }
tree_pids() {
    local -a kids; local i
    pids=("$pid")
    for ((i=0; i<${#pids[@]}; i++)); do
        kids=()
        { read -r -a kids < "/proc/${pids[i]}/task/${pids[i]}/children"; } 2>/dev/null || :
        pids+=("${kids[@]}")
    done
}
# Processes of the tree which can read from the panel FIFO.
panel_readers() {
    local id fd key value
    readers=0
    tree_pids
    for id in "${pids[@]}"; do
        for fd in /proc/"$id"/fd/*; do
            [[ $(readlink "$fd") == "$runtime_dir/in_panel" ]] || continue
            while read -r key value; do
                [[ $key != flags: ]] || ((8#$value % 4 == 1)) || { readers=$((readers+1)); reader_pid=$id; }
            done < "/proc/$id/fdinfo/${fd##*/}"
        done
    done
}

run_panel_messages() {
    panel_launcher_config "$1"
    start_launcher "$TMP_DIR/log"
    expect_shown '[full|none]'
    click '@echo 1'; expect_shown '[full|1]'
    click '@panel compact'; expect_shown '[compact|1]'
    external '@echo 2'; expect_shown '[compact|2]'
    external '@panel full'; expect_shown '[full|2]'
    click '@echo relay'; expect_shown '[full|relayed]'
    stop
    assert_absent "$runtime_dir/in_panel"
}
test_panel_messages_with_dzen2() { run_panel_messages dzen2; }
test_panel_messages_with_lemonbar() { run_panel_messages lemonbar; }

# dzen2 runs click commands with $SHELL: only the bar gets sh instead.
run_bar_shell() {
    panel_launcher_config "$1"
    stub test-bar <<'SCRIPT'
printf '%s' "$SHELL" > "$AUDIT_DIR/bar-shell"
exec cat >> "$AUDIT_DIR/frames"
SCRIPT
    stub lemonbar < "$TMP_DIR/bin/test-bar"
    cat >> "$TMP_DIR/mod_echo.shell" <<'SCRIPT'
#!/usr/bin/env bash
printf '%s' "$SHELL" > "$AUDIT_DIR/module-shell"
printf 'shell\n' > "$FIFO_FILE"
exec sleep 300
SCRIPT
    mv "$TMP_DIR/mod_echo.shell" "$TMP_DIR/mod_echo"; chmod +x "$TMP_DIR/mod_echo"
    local -x SHELL=/bin/other
    start_launcher "$TMP_DIR/log"
    expect_shown '[full|shell]'
    assert_file "$TMP_DIR/bar-shell" "$2"
    assert_file "$TMP_DIR/module-shell" /bin/other
    stop
}
test_dzen2_bar_runs_clicks_with_sh() { run_bar_shell dzen2 /bin/sh; }
# lemonbar commands run with bash -c, their environment stays.
test_lemonbar_keeps_the_shell() { run_bar_shell lemonbar /bin/other; }

test_other_output_never_changes_the_template_or_runs() {
    panel_launcher_config
    start_launcher "$TMP_DIR/log"
    expect_shown '[full|none]'
    local line long
    repeat x 4090 long
    for line in compact '' '@panel' '@panel ' '@ panel x' '@nosuch 1' '@../echo 1' \
        "\$(touch $TMP_DIR/bad)" "@echo$TMP_DIR" "@echo $long" "@panel $long"; do
        click "$line"
    done
    click '@panel boom'; click '@echo after'; expect_shown '[full|after]'
    assert_file "$TMP_DIR/template-args" $'<>\n<boom>\n'
    assert_absent "$TMP_DIR/bad"
    local text
    for text in 'Panel input ignored: compact' 'unknown module: nosuch' \
        'over 4095 bytes dropped' 'MAIN_format_template failed'; do
        expect_file "$TMP_DIR/log" "$text"
    done
    click '@panel compact'; expect_shown '[compact|after]'
    stop
}

test_hung_and_dead_modules_do_not_hold_other_clicks() {
    panel_launcher_config
    start_launcher "$TMP_DIR/log"
    local launcher=$pid
    expect_shown '[full|none]'
    # Sent by a child, so that a blocked write fails the test instead of the suite.
    export PANEL=$runtime_dir/in_panel
    start_shell <<'SCRIPT'
printf -v part '%1000s' ''
for ((i=0; i<100; i++)); do
    printf '%s\n' "@hung $part" "@dead $part" 1<> "$PANEL"
done
printf '@echo 1\n' 1<> "$PANEL"
SCRIPT
    expect_exit 0 "$proc" 5000
    expect_shown '[full|1]'
    click '@echo 2'; expect_shown '[full|2]'
    expect_file "$TMP_DIR/log" 'message queue is full'
    pid=$launcher proc=p1
    stop
}

test_early_message_reaches_the_template_after_the_first_one() {
    panel_launcher_config
    stub test-bar <<'SCRIPT'
printf '@panel early\n' 1<> "$TMP_DIR/in_panel"
exec cat >> "$AUDIT_DIR/frames"
SCRIPT
    start_launcher "$TMP_DIR/log"
    expect_shown '[early|none]'
    assert_file "$TMP_DIR/template-args" $'<>\n<early>\n'
    stop
}

test_panel_files_are_private_and_removed() {
    panel_launcher_config
    mkdir -m 755 "$runtime_dir"
    start_launcher "$TMP_DIR/log"
    expect_shown '[full|none]'
    assert_eq "$(stat -c %a "$runtime_dir" "$runtime_dir/in_panel" "$runtime_dir/in_echo")" $'700\n600\n600'
    panel_readers; assert_eq "$readers" 1
    local -a tracked=("${pids[@]}")
    stop
    local child
    for child in "${tracked[@]}"; do await process_stopped "$child"; done
    local -a left=("$runtime_dir"/{in,out}_* "$runtime_dir/template.fifo")
    for child in "${left[@]}"; do assert_absent "$child"; done
}

# The bar or the reader ends and nothing else happens: no frame, no message.
run_panel_end() {
    panel_launcher_config "$1"
    # One process, so that killing it closes both ends of the bar.
    stub test-bar <<'SCRIPT'
printf '%s\n' "$$" > "$AUDIT_DIR/bar-pid"
IFS= read -r line
printf '%s\n' "$line" >> "$AUDIT_DIR/frames"
exec 3<&0 # a closed stdin would end the stages before the bar
exec cat <> "$AUDIT_DIR/clicks"
SCRIPT
    stub lemonbar < "$TMP_DIR/bin/test-bar"
    start_launcher "$TMP_DIR/log"
    expect_file "$TMP_DIR/frames" '[full|'
    pause 1500 # let the modules draw, then nothing changes any more
    panel_readers; assert_eq "$readers" 1
    local -a tracked=("${pids[@]}")
    if [[ $2 == bar ]]; then signal TERM "$(<"$TMP_DIR/bar-pid")"
    else signal KILL "$reader_pid"; fi
    rpc "wait $proc 5000"
    local child
    for child in "${tracked[@]}"; do await process_stopped "$child"; done
    assert_absent "$runtime_dir/in_panel"
}
test_dzen2_exit_stops_the_launcher() { run_panel_end dzen2 bar; }
test_lemonbar_exit_stops_the_launcher() { run_panel_end lemonbar bar; }
test_reader_death_stops_the_launcher() { run_panel_end dzen2 reader; }

# A stage before the bar crashes. The bar leaves on EOF (normal) or stays.
run_stage_crash() {
    panel_launcher_config
    export BAR_STAYS=$2
    stub test-bar <<'SCRIPT'
cat >> "$AUDIT_DIR/frames"
[[ $BAR_STAYS == normal ]] || exec sleep 30
SCRIPT
    start_launcher "$TMP_DIR/log"
    expect_shown '[full|none]'
    tree_pids
    local id comm stage=''
    for id in "${pids[@]}"; do
        { read -r comm < "/proc/$id/comm"; } 2>/dev/null || continue
        [[ $comm != "$1"* ]] || stage=$id
    done
    [[ -n $stage ]] || fail "no process $1"
    local -a tracked=("${pids[@]}")
    signal KILL "$stage"
    rpc "wait $proc 5000"; assert_eq "$reply" 137
    local child
    for child in "${tracked[@]}"; do await process_stopped "$child"; done
}
test_multiplexer_crash_is_an_error() { run_stage_crash nolifebar-multi normal; }
test_replacer_crash_is_an_error() { run_stage_crash nolifebar-repla normal; }
test_multiplexer_crash_stops_a_bar_which_stays() { run_stage_crash nolifebar-multi stays; }
test_replacer_crash_stops_a_bar_which_stays() { run_stage_crash nolifebar-repla stays; }

# Processes which have the runtime directory of this test in their environment.
runtime_processes() {
    left=$(grep -lsxz "TMP_DIR=$runtime_dir" /proc/[0-9]*/environ) || :
}
no_runtime_processes() { runtime_processes; [[ -z $left ]]; }

test_signal_while_modules_load_leaves_nothing() {
    idle_launcher_config
    local i names='' number status
    for ((i=0; i<32; i++)); do
        cp "$TMP_DIR/mod_idle" "$TMP_DIR/mod_m$i"; names+=" m$i"
    done
    printf 'CFG_MODULES=(%s)\n' "$names" >> "$config"
    for number in 15:143 2:130 15:143 2:130; do
        status=${number#*:} number=${number%:*}
        # The suite runs in the background, where SIGINT is ignored.
        start_shell <<SCRIPT
exec env --default-signal=INT "\$TEST_BASH" "\$TEST_ROOT/bin/nolifebar-start" "$config" > "\$TMP_DIR/log" 2>&1
SCRIPT
        await test -p "$runtime_dir/out_m3"
        signal "$number"
        rpc "wait $proc 8000"; assert_eq "$reply" "$status"
        await no_runtime_processes
        local -a fifos=("$runtime_dir"/{in,out}_*)
        [[ ! -e ${fifos[0]} && ! -e ${fifos[1]} ]] || fail "FIFOs left: ${fifos[*]:0:3}"
        rm -f "$TMP_DIR/frames"
    done
}

test_link_in_place_of_the_runtime_directory_is_refused() {
    idle_launcher_config
    mkdir "$TMP_DIR/target"
    printf '1\n' > "$TMP_DIR/target/launcher.pid"
    printf 'keep' > "$TMP_DIR/target/out_idle"
    ln -s "$TMP_DIR/target" "$runtime_dir"
    start_launcher "$TMP_DIR/log"
    expect_exit 1
    file_has "$TMP_DIR/log" 'not a directory of this user'
    assert_file "$TMP_DIR/target/out_idle" keep
    assert_file "$TMP_DIR/target/launcher.pid" $'1\n'
}

test_module_named_panel_is_refused() {
    idle_launcher_config
    printf 'CFG_MODULES=(panel)\n' >> "$config"
    start_launcher "$TMP_DIR/log"
    expect_exit 1
    file_has "$TMP_DIR/log" "Invalid module name 'panel'"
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
