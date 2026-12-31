#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"

modules_setup() {
    export CFG_BACKEND=dzen2
    local name
    for name in nolifebar-xtitle nolifebar-xworkspaces nolifebar-kbd nolifebar-pa-status pactl cava awk systemctl journalctl nvidia-smi convert xprop xdotool xkb-switch; do
        stub "$name" <<< 'exit 0'
    done
    # Legacy module tests publish to a regular file, as in the original suite.
    close_channel output; rm "$FIFO_FILE"
}
TEST_SETUP=modules_setup
popup_module() {
    { cat <<'SCRIPT'
CFG_DZEN2_POPUP_CMD=(popup-backend --custom)
com_x11_get_good_tooltip_position() {
    printf '%s %s\n' "$3" "$4" > "$TMP_DIR/geometry"
    printf -v "$1" 10
    printf -v "$2" 20
}
render_popup() { printf 'BODY %s\n' "${state:-initial}"; }
SCRIPT
      cat; } > "$TMP_DIR/popup.bash"
    run_module time < "$TMP_DIR/popup.bash"
}

test_popup_static_and_single() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
printf "%s\n" "$@" > "$TMP_DIR/args"
cat > "$TMP_DIR/frame"
SCRIPT
    popup_module <<'SCRIPT'
com_dzen2_popup -title Example -width 320 -rows 3 -line_height 20 -delay 6 -render render_popup
SCRIPT
    assert_file "$TMP_DIR/geometry" $'320 80\n'
    file_text "$TMP_DIR/args"; assert_has "$text" $'--custom\n'; assert_has "$text" $'-p\n6\n'
    file_text "$TMP_DIR/frame"; assert_has "$text" $'^tw()^fn(<POPUP_FN_BIG>)Example\n^cs()\nBODY initial\n'
    popup_module <<'SCRIPT'
com_dzen2_popup -height 420 -width 600 -render render_popup
SCRIPT
    assert_file "$TMP_DIR/geometry" $'600 420\n'
    file_text "$TMP_DIR/args"; assert_lacks "$text" $'-l\n'
    file_text "$TMP_DIR/frame"; assert_lacks "$text" '^tw()'
}

test_popup_refresh_action_and_eof() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
printf '%s\n' "$BASHPID" > "$TMP_DIR/popup-pid"
frame() {
    while IFS= read -r line; do
        printf '%s\n' "$line" >> "$TMP_DIR/frames"
        [[ $line == BODY* ]] && return
    done
    exit 12
}
frame
printf 'REFRESH\n'
frame
printf 'CHANGE value with spaces\n'
frame
SCRIPT
    popup_module <<'SCRIPT'
action_popup() { printf '%s\n' "$1" > "$TMP_DIR/action"; state=changed; }
com_dzen2_popup -render render_popup -on_action action_popup || exit
printf 'AFTER\n'
SCRIPT
    # Check the body sequence separately from headers.
    assert_eq "$(grep '^BODY ' "$TMP_DIR/frames")" $'BODY initial\nBODY initial\nBODY changed'
    assert_file "$TMP_DIR/action" $'CHANGE value with spaces\n'
    assert_absent "/proc/$(<"$TMP_DIR/popup-pid")"
}

test_popup_renderer_failure_cleans_child() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
printf '%s\n' "$BASHPID" > "$TMP_DIR/popup-pid"
while IFS= read -r line; do :; done
SCRIPT
    popup_module <<'SCRIPT'
render_popup() { printf 'BODY\n'; return 7; }
action_popup() { :; }
com_dzen2_popup -render render_popup -on_action action_popup
[[ $? == 7 ]] || exit 11
SCRIPT
    if [[ -f $TMP_DIR/popup-pid ]]; then assert_absent "/proc/$(<"$TMP_DIR/popup-pid")"; fi
}

test_popup_termination_cleans_child() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
printf '%s\n' "$BASHPID" > "$TMP_DIR/popup-pid"
while IFS= read -r line; do
    [[ $line != BODY* ]] || printf 'READY\n'
done
SCRIPT
    popup_module <<'SCRIPT'
action_popup() {
    [[ $1 != READY ]] || kill -TERM "$BASHPID"
    return 1
}
com_dzen2_popup -render render_popup -on_action action_popup
[[ $? == 143 ]] || exit 11
SCRIPT
    assert_absent "/proc/$(<"$TMP_DIR/popup-pid")"
}

test_popup_click_policy_independent_of_handler() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
printf '%s\n' "$@" > "$TMP_DIR/args"
while IFS= read -r line; do
    [[ $line != BODY* ]] || break
done
# An unknown command must not try to execute an empty callback.
printf 'UNKNOWN\nREFRESH\n'
while IFS= read -r line; do
    [[ $line != BODY* ]] || break
done
SCRIPT
    local options binding i
    local -a opts=('-on_left_click refresh' '-on_action action_popup' '-on_left_click refresh -on_action action_popup')
    local -a bindings=('button1=print:REFRESH' 'button1=exit' 'button1=print:REFRESH')
    for i in 0 1 2; do
        popup_module <<SCRIPT
action_popup() { return 1; }
com_dzen2_popup -render render_popup ${opts[i]}
SCRIPT
        file_text "$TMP_DIR/args"
        assert_has "$text" $'-e\n'"onstart=uncollapse;${bindings[i]};button3=exit"$'\n'
    done
}

test_popup_action_can_send_to_the_panel() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
printf 'GO\n'
exec cat > /dev/null
SCRIPT
    mkfifo "$TMP_DIR/in_panel"; open_fifo panel "$TMP_DIR/in_panel"
    popup_module <<'SCRIPT'
action_popup() { com_msg_send panel compact; kill -TERM "$BASHPID"; }
com_dzen2_popup -render render_popup -on_action action_popup
[[ $? == 143 ]] || exit 11
SCRIPT
    expect_line panel $'@panel compact\n'
}

# dzen2 runs click commands with $SHELL, the popup gets sh; handlers do not.
test_popup_dzen2_runs_clicks_with_sh() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
printf '%s' "$SHELL" > "$TMP_DIR/popup-shell"
printf 'GO\n'
exec cat > /dev/null
SCRIPT
    local -x SHELL=/bin/other
    local options
    for options in '' '-on_action action_popup'; do
        rm -f "$TMP_DIR/popup-shell"
        popup_module <<SCRIPT
action_popup() { printf '%s' "\$SHELL" > "\$TMP_DIR/handler-shell"; kill -TERM "\$BASHPID"; }
com_dzen2_popup -render render_popup $options
[[ \$SHELL == /bin/other ]] || exit 12
exit 0
SCRIPT
        assert_file "$TMP_DIR/popup-shell" /bin/sh
    done
    assert_file "$TMP_DIR/handler-shell" /bin/other
}

test_popup_renderer_arguments() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<'SCRIPT'
cat > "$TMP_DIR/frame"
SCRIPT
    popup_module <<'SCRIPT'
render_popup() { printf '<%s>\n' "$@"; }
com_dzen2_popup -render render_popup -- 'two words' '' '-height' $'line1\nline2'
SCRIPT
    file_text "$TMP_DIR/frame"
    [[ $text == *$'<two words>\n<>\n<-height>\n<line1\nline2>\n' ]]
}

test_popup_rejects_invalid_options() {
    stub nolifebar-replacer <<< cat
    stub popup-backend <<< 'exit 99'
    popup_module <<'SCRIPT'
for options in '-width 0' '-on_left_click unknown' '-height 420 -rows 2' '-title X -height 420' '-rows bad' '-render missing' '-title'; do
    com_dzen2_popup -render render_popup $options
    [[ $? == 2 ]] || exit 11
done
SCRIPT
    assert_absent "$TMP_DIR/geometry"
}

test_all_modules_preserve_config() {
    cat > "$RESOURCE_FILE" <<'CONFIG'
CFG_HEIGHT=30
CFG_POPUP_LINE_HEIGHT=17
CFG_DZEN2_POPUP_CMD=(custom-popup --flag)
CFG_STATUS_BAR_CMD=(custom-bar --flag)
CONFIG
    local module
    for module in "$CORE"/mod_*; do
        [[ ${module##*/} != *.* ]] || continue
        run_module "${module##*/mod_}" <<'SCRIPT'
printf 'CONFIG %s %s %s\n' "$CFG_POPUP_LINE_HEIGHT" "${CFG_DZEN2_POPUP_CMD[*]}" "${CFG_STATUS_BAR_CMD[*]}"
SCRIPT
        assert_has "$output" $'CONFIG 17 custom-popup --flag custom-bar --flag\n'
    done
}

test_fallbacks() {
    run_module pulse <<'SCRIPT'
mod_draw_default 42 no default
mod_draw_default 42 yes default
SCRIPT
    assert_has "$output" $'Vol: 42%\nMuted   \n'
    run_module network <<'SCRIPT'
g_network_metric_values=([rx]=10 [tx]=20 [ping]=47)
mod_draw_default
SCRIPT
    assert_eq "$output" $'Down:   10KB, Up:   20KB, Ping: 47ms\n'
    stub nolifebar-xtitle <<'SCRIPT'
printf 'abcdef\nabcdefghijkl\n'
SCRIPT
    run_module xtitle <<'SCRIPT'
mod_init_vars
c_max_length=8
nolifebar-xtitle | xtitle_truncate_text "$c_ellipsis" "$c_max_length"
SCRIPT
    assert_eq "$output" $'abcdef\nabcdefg…\n'
}

test_xtitle_backend_escaping_after_truncation() {
    export CFG_BACKEND=plain
    run_module xtitle <<'SCRIPT'
mod_init_vars
(
    CFG_BACKEND=lemonbar; com_backend_load
    printf '%s\n' '%{A:reboot:}x%{A}' '%%{F#fff}' '👾^' | xtitle_truncate_text "$c_ellipsis" "$c_max_length"
    xtitle_truncate_text "$c_ellipsis" 5 <<< 'abc%{A}'
    xtitle_truncate_text '{A}' 5 <<< 'abc%xyz'
)
(
    CFG_BACKEND=dzen2; com_backend_load
    xtitle_truncate_text "$c_ellipsis" 5 <<< 'a^%{'
    xtitle_truncate_text "$c_ellipsis" 5 <<< 'a^%{A}'
)
xtitle_truncate_text "$c_ellipsis" 5 <<< 'a^%{'
xtitle_truncate_text "$c_ellipsis" 5 <<< 'a^%{A}'
SCRIPT
    assert_eq "$output" $'% {A:reboot:}x% {A}\n%% {F#fff}\n👾^\nabc%…\nabc% {A}\na^^%{\na^^%{…\na^%{\na^%{…\n'
}

test_network_ping_loss_and_recovery() {
    export LC_ALL=C.utf8 LANGUAGE=uk:ru
    stub ping <<'SCRIPT'
[[ $LC_ALL == C && " $* " == *' -O '* && " $* " == *' -n '* ]] || exit 12
printf '%s\n'     'PING example (192.0.2.1) 56(84) bytes of data.'     '64 bytes from 192.0.2.1: icmp_seq=1 ttl=64 time=47.8 ms'     'no answer yet for icmp_seq=2'     '64 bytes from 192.0.2.1: icmp_seq=3 ttl=64 time=21.5 ms'     'From 192.0.2.2 icmp_seq=4 Destination Host Unreachable'
printf '%s\n' 'ping: sendmsg: Network is unreachable' >&2
printf '%s\n'     '64 bytes from 192.0.2.1: icmp_seq=6 ttl=64 time<1 ms'     '64 bytes from 192.0.2.1: icmp_seq=7 ttl=64 time=invalid ms'
SCRIPT
    run_module network <<'SCRIPT'
c_ping_host=example
c_ping_interval=7
c_ping_params=(-W 2)
exec {_com_event_wait_fd}</dev/null
com_snapshot_emit() { printf '%s\n' "${g_network_aux[ping]}"; }
waits=0
com_event_collect_wait() { printf 'WAIT %s\n' "$1"; ((++waits < 1)) || exit 0; }
network_run_ping_cmd
SCRIPT
    assert_eq "$output" $'47\n--\n21\n--\n--\n1\n--\nWAIT 30\n'
    # The same reason for an exit is logged once.
    stub ping <<< 'echo "ping: github.com: no DNS" >&2; exit 2'
    run_module network <<'SCRIPT'
c_ping_interval=7
c_ping_params=()
exec {_com_event_wait_fd}</dev/null
com_snapshot_emit() { :; }
waits=0
com_event_collect_wait() { ((++waits < 3)) || exit 0; }
network_run_ping_cmd
SCRIPT
    assert_eq "$diagnostics" $'ping exited, retry in 30 s. ping: github.com: no DNS\n'
}

test_network_ping_exit_is_retried() {
    stub ping <<'SCRIPT'
if [[ ! -f $TMP_DIR/failed ]]; then
    : > "$TMP_DIR/failed"
    printf '64 bytes from 192.0.2.1: icmp_seq=1 ttl=64 time=11 ms\n'
    sleep .3
    printf 'ping: github.com: Temporary failure in name resolution\n' >&2
    exit 2
fi
until [[ -f $TMP_DIR/go ]]; do sleep .02; done
printf '64 bytes from 192.0.2.1: icmp_seq=1 ttl=64 time=48.2 ms\n'
exec sleep 30
SCRIPT
    : > "$FIFO_FILE"
    start_module network <<'SCRIPT'
# Do not wait 30 seconds in the test.
definition=$(declare -f com_event_collect_wait)
eval "real_wait ${definition#com_event_collect_wait }"
com_event_collect_wait() { if [[ $1 == 30 ]]; then real_wait .05; else real_wait "$1"; fi; }
mod_init_vars
c_interval=.05
c_monitor_ssid_enable=0
mod_init_draw
_com_module_draw_fn=mod_draw_default
mod_loop
SCRIPT
    expect_file "$FIFO_FILE" 'Ping: 11ms'
    expect_file "$FIFO_FILE" 'Ping: --ms'
    alive
    : > "$TMP_DIR/go"
    expect_file "$FIFO_FILE" 'Ping: 48ms'
    stop
}

test_network_empty_first_frame() {
    run_module network <<'SCRIPT'
mod_init_vars
mod_draw_default || exit 11
SCRIPT
    assert_eq "$output" $'\n'
    assert_eq "$diagnostics" ''
}

test_network_wireless_interface() {
    printf '%s\n' \
        'Inter-| sta-|   Quality        |   Discarded packets               | Missed | WE' \
        ' face | tus | link level noise |  nwid  crypt   frag  retry   misc | beacon | 22' \
        '   wl0: 0000   50.  -60.  -256        0      0      0      0      0        0' \
        ' wlan1: 0000   40.  -71.  -256        0      0      0      0      0        0' > "$TMP_DIR/wireless"
    run_module network <<'SCRIPT'
g_network_wireless_file=$TMP_DIR/wireless
for wanted in '' wlan1 wl9 wl; do
    interface=-- signal=-
    network_get_wireless_interface_and_signal interface signal "$wanted"
    printf '%s %s %s\n' "$?" "$interface" "$signal"
done
mod_init_vars
c_monitor_ssid_interface=wl9
com_snapshot_emit() { printf '%s\n' "${g_network_metric_values[wifi_status]}"; }
com_event_collect_wait() { exit 0; }
mod_collect
SCRIPT
    assert_eq "$output" $'0 wl0 60\n0 wlan1 71\n1 -- -\n1 -- -\nOff\n'
}

# Counters and uptime are files, each wait moves them one step forward.
test_network_speed_uses_elapsed_time_and_survives_counter_resets() {
    run_module network <<'SCRIPT'
mkdir "$TMP_DIR/eth0"
g_network_uptime_file=$TMP_DIR/uptime
# uptime in hundredths, rx bytes of eth0, rx bytes of eth1 (- is absent)
steps=('100000 500000 -'
       '100050 551200 -'    # 50 KB in 0.5 s
       '100050 602400 -'    # no time passed: the sample is skipped
       '100250 602400 -'    # 50 KB in 2 s
       '100350 1000 -'      # counter reset
       '100450 103400 9000000' # 100 KB, eth1 appears
       '100550 103400 -'    # eth1 disappears
       '106550 103400 -'    # a minute later
       '106650 308200 -')   # 200 KB
step=0
apply() {
    local uptime rx0 rx1
    read -r uptime rx0 rx1 <<< "${steps[step]}"
    printf '%d.%02d 0.00\n' $((uptime / 100)) $((uptime % 100)) > "$TMP_DIR/uptime"
    printf '%s\n' "$rx0" > "$TMP_DIR/eth0/rx_bytes"
    printf '0\n' > "$TMP_DIR/eth0/tx_bytes"
    rm -rf "$TMP_DIR/eth1"
    [[ $rx1 == - ]] || { mkdir "$TMP_DIR/eth1"; printf '%s\n' "$rx1" > "$TMP_DIR/eth1/rx_bytes"; }
}
mod_init_vars
c_interval=.5
c_history_size=3
mod_init_draw() { :; }
g_network_interfaces=("$TMP_DIR/eth*")
g_network_rx_history_values=(0 0 0) g_network_tx_history_values=(0 0 0)
com_snapshot_emit() {
    printf '%s %s %s\n' "${g_network_metric_values[rx]}" "${g_network_metric_values[rx_60]}" "${#g_network_rx_history_60[@]}"
}
com_event_collect_wait() {
    [[ $1 == .5 ]] || exit 11
    step=$((step + 1))
    ((step < ${#steps[@]})) || exit 0
    apply
}
apply
mod_collect
SCRIPT
    assert_eq "$output" $'0 0 0\n100 100 1\n100 100 1\n25 40 2\n0 28 3\n100 44 4\n0 36 5\n0 0 1\n200 200 1\n'
}

test_network_ssid_is_not_markup() {
    export CFG_BACKEND=dzen2 CFG_HEIGHT=24
    run_module network <<'SCRIPT'
mod_init_vars
mod_init_draw() { :; }
data=$(
    g_network_metric_values=([wifi_ssid]='^ca(1,x)' [wifi_active_interface]=wl0)
    g_network_metric_formatted=([wifi_ssid]='ID ^ca(1,x)' [wifi_active_interface]='Iw wl0')
    com_snapshot_emit g_network_metric_values g_network_metric_formatted g_network_metric_alerts g_network_rx_history_values g_network_tx_history_values g_network_rx_history_60 g_network_tx_history_60 | { IFS= read -r -d '' record; printf '%s' "$record"; }
)
mod_on_data "$data" || exit 11
printf '%s\n' "${g_network_metric_formatted[wifi_ssid]}" "${g_network_metric_values[wifi_ssid]}"
c_visible_metrics_short=(wifi_ssid)
g_network_show_short_metric=1
com_dzen2_draw_log_history() { printf -v "$1" history; }
printf 'frame=%s\n' "$(mod_draw_dzen2)"
SCRIPT
    assert_has "$output" $'ID ^^ca(1,x)\n^ca(1,x)\nframe='
    assert_has "${output#*frame=}" 'ID ^^ca(1,x)'
    assert_lacks "${output#*frame=}" 'ID ^ca('
    # The popup is drawn by dzen2 also when the panel is lemonbar.
    printf '%s\n' 'CFG_BACKEND=lemonbar' 'CFG_DZEN2_POPUP_CMD=(popup-backend)' > "$RESOURCE_FILE"
    export CFG_BACKEND=lemonbar
    stub popup-backend <<< 'cat'
    stub nolifebar-replacer <<< 'cat'
    run_module network <<'SCRIPT'
com_x11_get_good_tooltip_position() { printf -v "$1" 1; printf -v "$2" 2; }
mod_init_vars
g_network_metric_values=([wifi_ssid]='^ca(1,x)')
network_show_popup || exit 11
SCRIPT
    assert_has "$output" '^^ca(1,x)'
}

test_pactl_parser_locale_is_scoped() {
    rm "$TMP_DIR/bin/awk"
    export LC_ALL=C.utf8 LANGUAGE=uk:ru
    stub pactl <<'SCRIPT'
case $1 in
    info)
        [[ $LC_ALL == C ]] || exit 11
        printf 'Default Source: test-source\n' ;;
    get-sink-volume)
        [[ $LC_ALL == C ]] || exit 12
        printf 'Volume: front-left: 100 / 42%% / 0 dB\n' ;;
    set-sink-volume) printf '%s\n' "$*" ;;
esac
SCRIPT
    run_module cava_in <<'SCRIPT'
mod_init_vars
cava_in_default_create_config "$TMP_DIR/cava-config"
printf '%s\n' "$LC_ALL"
SCRIPT
    [[ $output == *$'C.utf8\n' ]]
    file_text "$TMP_DIR/cava-config"; assert_has "$text" 'source = "test-source"'
    run_module pulse <<'SCRIPT'
g_pulse_sink=test-sink
c_toggle_volume_min=10
g_pulse_volume=42
pulse_toggle_volume_level
printf '%s %s\n' "$g_pulse_toggle_volume" "$LC_ALL"
SCRIPT
    assert_eq "$output" $'set-sink-volume test-sink 10%\n42 C.utf8\n'
}

test_openvpn_does_not_parse_journal_language() {
    export LC_ALL=C.utf8 LANGUAGE=uk:ru
    stub systemctl <<'SCRIPT'
[[ $LC_ALL == C ]] || exit 11
if [[ -f $TMP_DIR/queried ]]; then
    printf 'inactive\n'
else
    touch "$TMP_DIR/queried"
    printf 'active\n'
fi
SCRIPT
    stub journalctl <<'SCRIPT'
printf 'Службу зупинено\n'
SCRIPT
    run_module openvpn <<'SCRIPT'
c_services=(test)
c_service_prefix=openvpn-
com_snapshot_emit() { printf '%s\n' "${g_openvpn_services_status[test]}"; }
mod_collect
SCRIPT
    assert_eq "$output" $'ON\nOFF\n'
}

test_memory_segments_and_swap_accounting() {
    run_module mem <<'SCRIPT'
g_mem_stats=(
    [mem_total]=1000 [mem_free]=200 [mem_available]=400
    [mem_buffers]=30 [mem_cached_raw]=300 [mem_shared]=50
    [mem_sreclaimable]=40 [zfs_arc_size]=150 [zfs_arc_c_min]=100
    [mem_swap_total]=500 [mem_swap_free]=350 [mem_swap_cache]=40
)
mem_calculate_stats || exit 11
printf '%s\n' "${g_mem_stats[mem_cached]} ${g_mem_stats[mem_used]} ${g_mem_stats[mem_used_without_arc]} ${g_mem_stats[mem_used_other]} ${g_mem_stats[mem_used_effective]} ${g_mem_stats[used_percentage]} ${g_mem_stats[mem_used_swap]}"
printf '%s\n' "$((g_mem_stats[mem_free] + g_mem_stats[zfs_arc_size] + g_mem_stats[mem_used_other] + g_mem_stats[mem_shared] + g_mem_stats[mem_buffers] + g_mem_stats[mem_cached]))"
g_mem_stats[zfs_arc_size]=0
g_mem_stats[mem_available]=0
mem_calculate_stats || exit 12
printf '%s\n' "${g_mem_stats[mem_used_without_arc]} ${g_mem_stats[mem_used_other]} ${g_mem_stats[mem_used_effective]} ${g_mem_stats[used_percentage]} ${g_mem_stats[mem_available]}"
g_mem_stats[zfs_arc_size]=600
if mem_calculate_stats; then exit 13; fi
SCRIPT
    # ARC 150 with c_min 100 pins 100: effective used 330 + 100 = 430 (43%).
    [[ $output == *$'290 480 330 280 430 43 150\n1000\n480 430 480 48 0\n' ]]
}

test_mem_collector_parses_meminfo_and_arcstats() {
    printf '%-16s%8s kB\n' MemTotal: 1000 MemFree: 200 MemAvailable: 400 Buffers: 30 \
        Cached: 300 SwapCached: 40 'Active(anon):' 9 SwapTotal: 500 SwapFree: 350 \
        Shmem: 50 SReclaimable: 40 > "$TMP_DIR/meminfo"
    printf '%-32s%-5s%s\n' name type data hits 4 7 c_min 4 102400 c 4 9 size 4 153600 > "$TMP_DIR/arcstats"
    run_module mem <<'SCRIPT'
g_mem_meminfo_file=$TMP_DIR/meminfo g_mem_arcstats_file=$TMP_DIR/arcstats
mod_init_vars
IFS=,
com_snapshot_emit() {
    local key
    for key in mem_total mem_free mem_available mem_buffers mem_cached_raw mem_shared \
               mem_sreclaimable mem_swap_total mem_swap_cache mem_swap_free zfs_arc_c_min zfs_arc_size; do
        printf '%s;' "${g_mem_stats[$key]}"
    done
}
com_event_collect_wait() { exit 0; }
mod_collect
SCRIPT
    assert_eq "$output" '1000;200;400;30;300;50;40;500;40;350;100;150;'
}

# A config may change IFS.
test_uptime_is_in_hundredths() {
    printf '1234.05 99.00\n' > "$TMP_DIR/uptime"
    run_module disk_io <<'SCRIPT'
IFS=,
com_util_get_uptime now "$TMP_DIR/uptime"
printf '%s\n' "$now"
com_util_get_uptime now
((now > 0)) || exit 11
SCRIPT
    assert_eq "$output" $'123405\n'
}

test_mem_popup_keeps_small_buffers_aligned() {
    run_module mem <<'SCRIPT'
com_dzen2_popup() { mem_popup_render 432; }
com_dzen2_draw_stacked_bar() { :; }
mod_init_vars
g_mem_stats=([mem_buffers]=512 [mem_total]=1000)
mem_show_popup
SCRIPT
    assert_has "$output" 'Buffers :             512KiB'
}

test_cpu_bar_settings_from_init_hooks() {
    export CFG_BACKEND=dzen2 CFG_HEIGHT=24 MOD_NAME=MOD_CPU_BARS
    cat > "$RESOURCE_FILE" <<'CONFIG'
MOD_CPU_BARS_init_dzen2_draw() {
    c_pcore_width=9
    com_util_cpu_get_adaptive_bar_params() { printf -v "$1" %s "$3"; }
}
CONFIG
    printf '%s\n' 'com_event_run() { com_snapshot_emit() { printf "[%s]" "${g_cpu_bars_usage[bar_params]}"; exit 0; }
com_event_collect_wait() { :; }; mod_collect; }' com_module_run > "$TMP_DIR/run.bash"
    run_module cpu_bars < "$TMP_DIR/run.bash"
    assert_eq "$output" '[9]'
    printf '%s\n' 'MOD_CPU_BARS_init_draw() { c_adaptive_bars=0; }' >> "$RESOURCE_FILE"
    run_module cpu_bars < "$TMP_DIR/run.bash"
    assert_eq "$output" '[]'
}

test_config_override_names() {
    export RESOURCE_FILE=$CORE/cfg-top-bar.rc
    run_module network <<'SCRIPT'
mod_init_vars
MOD_NETWORK_init_vars
printf 'CONFIG %s %s %s %s\n' "$c_rx_min_log_scale" "$c_interval" "$c_interface" "${c_metric_fmt[tx]}"
SCRIPT
    assert_has "$output" $'CONFIG 2 2 [ew]* ↑ %5sKB\n'
    run_module xtitle <<'SCRIPT'
mod_init_vars
MOD_XTITLE_init_vars
printf 'CONFIG %s\n' "$c_max_length"
SCRIPT
    assert_has "$output" $'CONFIG 60\n'
}

# An external module sources functions and the config itself, as before.
test_external_module_gets_the_backend() {
    printf '%s\n' 'CFG_BACKEND=dzen2' > "$RESOURCE_FILE"
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
source "$RESOURCE_FILE"
MOD_NAME=MOD_EXTERNAL
declare -A names=([a]=A) states=([a]=ON)
keys=(a)
mod_draw_dzen2() { local out; com_dzen2_draw_flags out names states keys; printf '%s\n' "$out"; }
mod_loop() { com_module_draw; exit 0; }
com_module_run
SCRIPT
    expect_exit 0
    drain "$proc.out"
    assert_has "$reply" '^ba('
}

# A second read would run the hooks of a config twice.
test_config_is_read_once() {
    printf '%s\n' 'printf x >> "$TMP_DIR/reads"' > "$RESOURCE_FILE"
    local header
    for header in $'source "$MODULE_CORE_DIR/functions"\nsource "$RESOURCE_FILE"' \
        'source "${MODULE_CORE_DIR:-$(dirname "$0")}/module"'; do
        rm -f "$TMP_DIR/reads"
        start_shell <<SCRIPT
$header
MOD_NAME=MOD_EXTERNAL
mod_draw_default() { printf 'frame\n'; }
mod_loop() { com_module_draw; exit 0; }
com_module_run
SCRIPT
        expect_exit 0
        drain "$proc.out"; assert_eq "$reply" $'frame\n'
        assert_file "$TMP_DIR/reads" x
    done
}

# Popups are drawn by dzen2 with every backend, but the module stays small.
test_popup_from_another_backend() {
    printf '%s\n' 'CFG_BACKEND=lemonbar' 'CFG_DZEN2_POPUP_CMD=(popup-backend)' > "$RESOURCE_FILE"
    stub popup-backend <<< 'cat'
    stub nolifebar-replacer <<< 'cat'
    run_module mem <<'SCRIPT'
com_x11_get_good_tooltip_position() { printf -v "$1" 1; printf -v "$2" 2; }
mod_init_vars
source "$TEST_ROOT/test/visual/data/normal/mem.bash"
mem_show_popup || exit 11
if declare -F com_dzen2_draw_stacked_bar >/dev/null; then exit 12; fi
SCRIPT
    assert_has "$output" 'Used (excl ARC cache): '
    assert_has "$output" '^ro('
}

test_battery_icons_exist() {
    run_module battery <<'SCRIPT'
mod_init_dzen2_vars
printf '%s\n' "${#c_battery_charging_chars[@]}" "${#c_battery_discharging_chars[@]}"
for icon in "${c_battery_charging_chars[@]}" "${c_battery_discharging_chars[@]}"; do
    icon=${icon#'^i('}; [[ -s ${icon%')'} ]] || exit 11
done
SCRIPT
    assert_eq "$output" $'9\n9\n'
}

test_default_template_has_no_accidental_clear() {
    export RESOURCE_FILE=$CORE/cfg-top-bar.rc
    run_module time <<'SCRIPT'
sleep() { :; }
[[ " ${CFG_MODULES[*]} " != *' ua_alerts '* ]] || exit 11
MAIN_format_template
SCRIPT
    assert_has "${output%$'\n'}" '{out_time}'
    [[ $output != *$'\n\n' ]]
}

# POSIX time zones need no tzdata.
test_time_popup_uses_city_zones_and_keeps_tz() {
    stub date <<< 'echo date >> "$TMP_DIR/forked"'
    stub xargs <<< 'echo xargs >> "$TMP_DIR/forked"'
    run_module time <<'SCRIPT'
mod_init_vars
c_popup_cities="  Tokyo East : JST-9
  Delhi: IST-5:30"
c_popup_format_date='%Z'
c_popup_format_date_addon='(%z)'
export TZ=UTC0
IFS=$'\n\t' # must not reach the zone names
time_popup_render
[[ $IFS == $'\n\t' ]] || exit 11
printf '%s %(%z)T\n' "$TZ" -1
unset TZ
time_popup_render >/dev/null
printf '%s\n' "${TZ-unset}"
c_popup_cities='Empty: UTC0'
c_popup_format_date='' c_popup_format_date_addon=''
time_popup_render
SCRIPT
    assert_has "$output" '  Tokyo East  : ^fn(<POPUP_FN_BIG>)^fg(<POPUP_BAR2>)JST ^fg(<POPUP_BAR4>)^fn(<POPUP_FN>)(+0900)'
    assert_has "$output" '  Delhi       : ^fn(<POPUP_FN_BIG>)^fg(<POPUP_BAR2>)IST ^fg(<POPUP_BAR4>)^fn(<POPUP_FN>)(+0530)'
    assert_has "$output" $'\nUTC0 +0000\nunset\n'
    assert_has "$output" '  Empty       : ^fn(<POPUP_FN_BIG>)^fg(<POPUP_BAR2>) ^fg(<POPUP_BAR4>)^fn(<POPUP_FN>)'$'\n'
    assert_absent "$TMP_DIR/forked"
}

test_battery_popup_values() {
    run_module battery <<'SCRIPT'
mod_init_vars
c_battery_path=$TMP_DIR/batteries
bat=$c_battery_path/BAT0
mkdir -p "$bat"
for item in capacity=80 'status=Not charging' charge_full=45 charge_full_design=50 \
    cycle_count=12 voltage_now=12345678 current_now=-1234567 temp=305 'manufacturer=ACME  ' \
    model_name=X1; do
    printf '%s\n' "${item#*=}" > "$bat/${item%%=*}"
done
com_dzen2_popup() {
    while (($#)); do
        if [[ $1 == -rows ]]; then printf 'ROWS %s\n' "$2"; fi
        if [[ $1 == -- ]]; then printf '%s' "$2"; fi
        shift
    done
}
battery_show_popup
SCRIPT
    assert_eq "$output" 'ROWS 5
^fg(<POPUP_HEADER>)^fn(<POPUP_FN_BIG>)BAT0: 80% Not charging^fn(<POPUP_FN>)^fg()
  Health    : 90% (12 cycles)
  Temp      : 30.5 C
  Voltage   : 12.35V @ -1235mA
^fg(<WIDGET_INACTIVE>)  ACME X1^fg()
'
}

test_battery_popup_device_text_is_not_markup() {
    local CFG_BACKEND
    for CFG_BACKEND in dzen2 lemonbar; do
        export CFG_BACKEND
        run_module battery <<'SCRIPT'
mod_init_vars
bat=$TMP_DIR/batteries/BAT0
mkdir -p "$bat"
for item in status technology manufacturer model_name; do
    printf '^ca(1,%s)X^ca()\n' "$item" > "$bat/$item"
done
battery_format_battery_info "$bat"
SCRIPT
        assert_has "$output" ' ^^ca(1,status)X^^ca()^fn('
        assert_has "$output" '  ^^ca(1,manufacturer)X^^ca() ^^ca(1,model_name)X^^ca() (^^ca(1,technology)X^^ca())^fg()'
    done
}

test_cpu_default_renderer() {
    export CFG_BACKEND=plain MOD_NAME=MOD_CPU_BARS
    run_module cpu_bars <<'SCRIPT'
com_event_run() {
    g_cpu_bars_usage=([total_perc]=9 [nice_perc]=1 [user_perc]=2 [system_perc]=3 [virt_perc]=3)
    cpu_bars_build_draw_args
    mod_render
    g_cpu_bars_usage=([total_perc]=100 [nice_perc]=0 [user_perc]=100 [system_perc]=0 [virt_perc]=0)
    cpu_bars_build_draw_args
    mod_render
    exit 0
}
com_module_run
SCRIPT
    assert_eq "$output" $'CPU   9%\nCPU 100%\n'
}

test_cpu_custom_backend_does_not_build_dzen_graphics() {
    export CFG_BACKEND=plain
    run_module cpu_bars <<'SCRIPT'
mod_init_vars
com_dzen2_draw_h_stacked_bars() { echo WRONG_BACKEND; exit 11; }
plain_draw() { printf 'CPU %s\n' "$3"; }
_com_module_draw_fn=plain_draw
g_cpu_bars_previous_stats=('cpu 10 0 0 90 0 0 0 0 0 0')
g_cpu_bars_current_stats=('cpu 20 0 0 180 0 0 0 0 0 0')
cpu_bars_calculate_usage
cpu_bars_build_draw_args
cpu_bars_redraw
SCRIPT
    assert_has "$output" $'CPU 10\n'
}

test_battery_hotplug_and_clear() {
    run_module battery <<'SCRIPT'
mod_init_vars
c_battery_path="$TMP_DIR/batteries"
_com_module_draw_fn=mod_draw_default
steps=0
com_snapshot_emit() { mod_render; }
com_event_collect_wait() {
    steps=$((steps + 1))
    case "$steps" in
        1) [[ ${g_battery_info[missing]} == 1 ]] || exit 11
           mkdir -p "$c_battery_path/BAT0"
           printf '75\n' > "$c_battery_path/BAT0/capacity"
           printf 'Charging\n' > "$c_battery_path/BAT0/status" ;;
        2) mv "$c_battery_path/BAT0" "$c_battery_path/removed" ;;
        3) [[ ${g_battery_info[missing]} == 1 ]] || exit 12
           echo HOTPLUG_OK
           exit 0 ;;
    esac
}
mod_collect
exit 13
SCRIPT
    assert_has "$output" 'Battery:  75% [Charging]'
    assert_has "$output" HOTPLUG_OK
}

test_xmonad_properties_and_renderers() {
    run_module xmonad <<'SCRIPT'
CFG_HEIGHT=30
mod_init_vars
c_layout_icons=([tall]='^i(tall.xbm)')
xmonad_parse_property '_XMONAD_LOG_LAYOUT = "a\"b\\c^d \303\251 = \"x\""' || exit 11
printf '<%s>\n' "${g_xmonad_state[layout]}"
mod_draw_dzen2
xmonad_parse_property '_XMONAD_LOG_LAYOUT = "t\tn\nx \\n"' || exit 12
printf '<%s>\n' "${g_xmonad_state[layout]}"
if xmonad_parse_property 'unrelated'; then exit 13; fi
xmonad_parse_property '_XMONAD_LOG_LAYOUT:  not found.' || exit 14
xmonad_parse_property '_XMONAD_LOG_POSITION = ' || exit 15
mod_draw_dzen2
mod_draw_default
g_xmonad_state=([layout]=tall [position]=2/7 [hidden]=3 [float]=1 [key_prefix]=M-x)
mod_draw_dzen2
mod_draw_default
for icon in "$c_icons_dir"/*.xbm; do [[ -s $icon ]] || exit 16; done
mod_init_vars
for icon in "${c_layout_icons[@]}"; do icon=${icon#'^i('}; [[ -s ${icon%')'} ]] || exit 17; done
SCRIPT
    local expected='<a"b\c^d é = "x">
^fn(<FN_MEDIUM>)^fg(<WIDGET_ACTIVE>)a"b\c^^d é = "x"^fg()^fn()
<t n x \n>


^fn(<FN_MEDIUM>)^fg(<WIDGET_ACTIVE>)^i(tall.xbm)^fg()^p(2)^ib(1)^fn(<FN_2_ROWS>)^fg(<WIDGET_INACTIVE>)^p(_TOP)^p(_LOCK_X)^p(0;15)+3^p(0;-15)^p(_UNLOCK_X)^p(-1)^p(0;2)2/7^p()^ib()^fg()^fn(<FN_MEDIUM>) ^fg(<WIDGET_ACTIVE>)float^fg() ^bg(<WIDGET_ACTIVE>)^fg(<WIDGET_FLAG_BG>) M-x ^fg()^bg()^fn()
tall 2/7 +3 float M-x
'
    assert_eq "$output" "$expected"
}

test_xmonad_hints_settings_and_renderers() {
    # The window is replaced by a file, so the exact text can be compared.
    local setup='CFG_HEIGHT=30 MOD_NAME=MOD_XMONAD CFG_STATUS_BAR_CMD=(dzen2 -dock -p -e "button3=" -p 5 -h 30)
xmonad_parse_property "_XMONAD_LOG_KEY_PREFIX = \"M-^\"" || exit 11
xmonad_parse_property "_XMONAD_LOG_KEY_HINTS = \"t\\tTerm ^ca(1,x)\\n/\\t%{A1:x:} 5%\\nz\"" || exit 12
save() { cat > "$TMP_DIR/hints"; }
show() { mod_init_draw; g_xmonad_hints_header=""; c_hints_cmd=(save); xmonad_hints_update; xmonad_hints_close; wait; cat "$TMP_DIR/hints"; }
'
    stub nolifebar-replacer <<< 'exec cat'
    stub dzen2 <<< 'exit 0'
    export CFG_BACKEND=dzen2
    run_module xmonad <<< "$setup"'com_backend_load; mod_init_vars; mod_init_dzen2_vars
printf "%s\n" "${c_hints_cmd[*]}"
show'
    assert_eq "$output" 'dzen2 -e button3= -h 30
^bg(<WIDGET_ACTIVE>)^fg(<WIDGET_FLAG_BG>) M-^^ ^fg()^bg()  ^fg(<BAR4>)t^fg() Term ^^ca(1,x) ^fg(<WIDGET_INACTIVE>)│^fg() ^fg(<BAR4>)/^fg() %{A1:x:} 5% ^fg(<WIDGET_INACTIVE>)│^fg() ^fg(<BAR4>)z^fg() 
'
    # Nothing is printed besides the formats and the data.
    run_module xmonad <<< "$setup"'com_backend_load; mod_init_vars; mod_init_dzen2_vars
c_hints_prefix_fmt="%s" c_hints_item_fmt="[%s%s]" c_hints_separator=""
show'
    assert_eq "$output" $'M-^^[tTerm ^^ca(1,x)][/%{A1:x:} 5%][z]\n'
    run_module xmonad <<< "$setup"'com_backend_load; mod_init_vars
MOD_XMONAD_draw_hints() { printf "any %s\n" "$1"; }
show
MOD_XMONAD_draw_hints_dzen2() { printf "dzen2 %s\n" "${g_xmonad_hint_keys[*]}"; }
g_xmonad_hints_shown=""; show'
    assert_eq "$output" $'any M-^^\ndzen2 t / z\n'
    # A description equal to a layout name becomes its icon, only as a whole.
    local icons='c_layout_icons=([tall]="^i(tall.xbm)")
c_hints_prefix_fmt="" c_hints_item_fmt="[%s %s]" c_hints_separator=""
g_xmonad_state[key_hints]=$'"'t\ttall\nl\ttall layout\nc\ta^b\nz'"'
'
    run_module xmonad <<< "$setup"'com_backend_load; mod_init_vars; mod_init_dzen2_vars
'"$icons"'show
c_hints_layout_icons=0 g_xmonad_hints_shown=""; show'
    assert_eq "$output" $'[t ^i(tall.xbm)][l tall layout][c a^^b][z ]\n[t tall][l tall layout][c a^^b][z ]\n'
    CFG_BACKEND=lemonbar run_module xmonad <<< "$setup"'com_backend_load; mod_init_vars; mod_init_lemonbar_vars
'"$icons"'show'
    assert_eq "$output" $'[t tall][l tall layout][c a^b][z ]\n'
    export CFG_BACKEND=lemonbar
    run_module xmonad <<< "$setup"'com_backend_load; mod_init_vars; mod_init_lemonbar_vars; mod_init_lemonbar_draw
printf "%s\n" "${c_hints_cmd[*]}"
c_hints_separator=" / "
show
g_xmonad_state[key_hints]=""
for i in {1..300}; do g_xmonad_state[key_hints]+="k$i"$'"'\\tОпис команди\\n'"'; done
show > "$TMP_DIR/long"
IFS= read -r line < "$TMP_DIR/long"
line=${line//<+([A-Z0-9_])>/#123456}
[[ $line == *"Опис команди …" ]] || exit 13
LC_ALL=C; ((${#line} > 3000 && ${#line} < 4095)) || exit 14'
    assert_eq "$output" 'com_lemonbar_start -d
%{B<WIDGET_ACTIVE>}%{F<WIDGET_FLAG_BG>} M-^ %{F-}%{B-}  %{F<BAR4>}t%{F-} Term ^ca(1,x) / %{F<BAR4>}/%{F-} % {A1:x:} 5% / %{F<BAR4>}z%{F-} 
'
}

test_xmonad_layout_mouse_actions() {
    local script='mod_init_vars
c_layout_icons=([tall]=ICON)
c_layout_click_cmd="custom-command arg"
c_layout_wheel_down_cmd=""
mod_init_dzen2_draw
g_xmonad_state=([layout]=tall [position]=1/2)
mod_draw_dzen2'
    stub xmonadctl <<< 'exit 0'
    run_module xmonad <<< "$script"
    assert_eq "$output" $'^fn(<FN_MEDIUM>)^ca(1, custom-command arg)^ca(4, xmonadctl next-layout)^fg(<WIDGET_ACTIVE>)ICON^fg()^ca()^ca()^p(2)^ib(1)^fn(<FN_2_ROWS>)^fg(<WIDGET_INACTIVE>)^p(_TOP)^p(0;2)1/2^p()^ib()^fg()^fn(<FN_MEDIUM>)^fn()\n'
    assert_lacks "$diagnostics" 'not found'
    # Hide any real xmonadctl; other commands keep working without it.
    run_module xmonad <<< "type() { [[ \$1 != xmonadctl ]] && builtin type \"\$@\"; }
$script"
    assert_eq "$output" $'^fn(<FN_MEDIUM>)^ca(1, custom-command arg)^fg(<WIDGET_ACTIVE>)ICON^fg()^ca()^p(2)^ib(1)^fn(<FN_2_ROWS>)^fg(<WIDGET_INACTIVE>)^p(_TOP)^p(0;2)1/2^p()^ib()^fg()^fn(<FN_MEDIUM>)^fn()\n'
    assert_has "$diagnostics" 'xmonadctl not found'
}

test_module_actions_toggle_views_without_rendering() {
    local name
    local -x ACTION
    for name in disk_io network nvidia cpu_bars time; do
        ACTION=view; [[ $name != time ]] || ACTION=fmt
        run_module "$name" <<'SCRIPT'
mod_init_vars
com_module_draw() { exit 90; }
mod_on_action "$ACTION"
[[ ! -e "$FIFO_FILE" ]] || exit 92
SCRIPT
        assert_has "$diagnostics" 'View switched: '
    done
}

test_disk_and_network_actions_change_the_view() {
    run_module disk_io <<'SCRIPT'
mod_init_vars
g_disk_io_show_short_metric=1
mod_on_action view; printf %s "$g_disk_io_show_short_metric"
mod_on_action view; printf %s "$g_disk_io_show_short_metric"
SCRIPT
    assert_eq "$output" 01
    run_module network <<'SCRIPT'
mod_init_vars
g_network_show_short_metric=1
mod_on_action view; printf %s "$g_network_show_short_metric"
mod_on_action view; printf %s "$g_network_show_short_metric"
SCRIPT
    assert_eq "$output" 01
}

test_module_actions_ignore_unknown_text() {
    local name
    for name in disk_io network nvidia cpu_bars time mem battery ua_alerts pulse; do
        run_module "$name" <<'SCRIPT'
mod_init_vars
before=$(for v in ${!g_@}; do declare -p "$v"; done)
for text in '' 1 2 Popup 'view ' compact 'x; exit 7'; do
    mod_on_action "$text" || exit 90
done
wait
after=$(for v in ${!g_@}; do declare -p "$v"; done)
[[ $after == "$before" ]] || { echo "$MOD_NAME changed: $before / $after" >&2; exit 91; }
SCRIPT
        assert_lacks "$diagnostics" 'View switched'
    done
}

test_cava_actions_ignore_unknown_text() {
    start_shell <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
source "$MODULE_CORE_DIR/sc.functions"
g_shared_cava_paused=$SOURCE_CONTROL_USER_VALUE_0
com_event_send_source_control() { printf '%s' "$1"; }
for text in '' 1 2 view popup; do mod_on_action "$text" || exit 90; done
printf '|'; mod_on_action pause; mod_on_action pause
SCRIPT
    expect_exit 0; drain "$proc.out"; assert_eq "$reply" '|10'
}

# Without MODULE_CORE_DIR the module header finds the library beside itself.
test_module_runs_without_the_launcher() {
    export CFG_BACKEND=plain MOD_NAME=MOD_TIME
    mkfifo "$FIFO_FILE"; open_fifo output "$FIFO_FILE"
    start_shell <<'SCRIPT'
exec env -u MODULE_CORE_DIR -u TMP_DIR bash "$CORE/mod_time"
SCRIPT
    read_line output
    assert_has "$line" :
    alive
    stop
}

test_disk_frame_has_click_bindings() {
    run_module disk_io <<'SCRIPT'
mod_init_vars
c_visible_metrics_short=()
com_dzen2_draw_log_history() { printf -v "$1" history; }
mod_draw_dzen2
SCRIPT
    assert_has "$output" '^ca(1, echo @test view)^ca(3, echo @test view)'
}

# Snapshots carry numbers only, so the renderer stays out of the collector.
test_cpu_collector_emits_data_without_markup() {
    export CFG_BACKEND=dzen2 CFG_HEIGHT=24
    run_module cpu_bars <<'SCRIPT'
mod_init_vars
c_adaptive_bars=0
mod_init_dzen2_draw
mod_collect_once() {
    local samples=0
    cpu_bars_get_cpu_stats() {
        local -n stats_ref=$1
        stats_ref=("cpu $((samples * 10)) 0 0 $((samples * 90)) 0 0 0 0 0 0"
                   "cpu0 $((samples * 30)) 0 0 $((samples * 70)) 0 0 0 0 0 0")
        samples=$((samples + 1))
    }
    com_event_collect_wait() { ((samples < 3)) || exit 0; }
    mod_collect
}
IFS= read -r -d '' payload < <(com_dzen2_draw_h_stacked_bars() { echo DRAWN_IN_COLLECTOR; }; mod_collect_once)
printf 'payload=%s\n' "$payload"
mod_on_data "$payload"
printf 'usage=%s;%s;%s\n' "${g_cpu_bars_usage[total]}" "${g_cpu_bars_usage[cores]}" "${g_cpu_bars_usage[total_perc]}"
_com_module_draw_fn=mod_draw_dzen2
printf 'frame='; mod_render
SCRIPT
    assert_has "$output" 'usage=0,100,0,0;0,300,0,0;10'
    local payload=${output%%$'\nusage='*}
    assert_lacks "$payload" '^'; assert_lacks "$payload" DRAWN_IN_COLLECTOR
    assert_has "${output#*frame=}" 'CPU 10%'; assert_has "${output#*frame=}" '^r('
}

test_cpu_redraw_uses_last_complete_sample() {
    export CFG_BACKEND=plain
    run_module cpu_bars <<'SCRIPT'
mod_init_vars
g_cpu_bars_previous_stats=('cpu 10 0 0 90 0 0 0 0 0 0')
g_cpu_bars_current_stats=('cpu 20 0 0 180 0 0 0 0 0 0')
render() { printf '%s %s\n' "$3" "$g_cpu_bars_show_total_only"; }
_com_module_draw_fn=render
cpu_bars_calculate_usage
cpu_bars_build_draw_args
cpu_bars_redraw
# The next sampling interval may have a new baseline but no new final sample.
g_cpu_bars_previous_stats=('cpu 40 0 0 360 0 0 0 0 0 0')
mod_on_action view
mod_render
SCRIPT
    [[ $output == *$'10 0\n10 1\n' ]]
}

test_nvidia_idle_click_keeps_collector_and_latest_sample() {
    stub nvidia-smi <<< 'exec cat'
    : > "$FIFO_FILE"
    start_module nvidia <<'SCRIPT'
mod_init_vars
render() { printf '%s|%s\n' "${g_nvidia_metric_values[power.draw]:-none}" "$g_nvidia_dzen2_show_short_metric"; }
_com_module_draw_fn=render
mod_loop
printf 'EOF\n'
SCRIPT
    local sample=$'0, Mock GPU, 10, 24.15, 100, 60, 40, 10, 50, 0, 0, 100, 200\n'
    expect_file "$FIFO_FILE" $'none|1\n'
    input "$sample"; expect_file "$FIFO_FILE" $'24|1\n'
    message view; expect_file "$FIFO_FILE" $'24|0\n'; alive
    input "${sample/24.15/31.25}"; expect_file "$FIFO_FILE" $'31|0\n'
    close_channel "$proc.in"; expect_exit 1
    drain "$proc.err"; assert_has "$reply" 'no restart'
}

test_cava_range_and_stop_all_stages() {
    export CFG_BACKEND=plain
    stub cava <<'SCRIPT'
printf '1;2;\n'
exec sleep 30
SCRIPT
    local name
    for name in cava_in cava_out; do
        run_module "$name" <<'SCRIPT'
mod_init_vars
[[ "$c_height" -gt 0 ]] || exit 11
c_fn_create_file=write_config
write_config() { : > "$1"; }
g_shared_cava_config_file="$TMP_DIR/cava.cfg"
g_shared_cava_fifo="$FIFO_FILE"
_com_module_draw_fn=cat
shared_cava_start_cava
pids=("$g_shared_cava_source_pid" "$g_shared_cava_filter_pid" "$g_shared_cava_pid")
shared_cava_stop_cava
for pid in "${pids[@]}"; do
    if kill -0 "$pid" 2>/dev/null; then exit 12; fi
done
[[ -z "$g_shared_cava_pid" ]] || exit 13
printf 'g_shared_cava_ok\n'
SCRIPT
        assert_has "$output" g_shared_cava_ok
    done
}

test_workspace_action_dependencies() {
    run_module xworkspaces <<'SCRIPT'
com_event_run() { :; }
com_util_check_dependencies() { printf '%s %s\n' "$_com_module_draw_fn" "$*"; }
for vars in : mod_init_dzen2_vars mod_init_lemonbar_vars; do
    for _com_module_draw_fn in mod_draw_default mod_draw_lemonbar MOD_XWORKSPACES_draw_dzen2; do
        printf '%s\n' "$vars"
        mod_init_vars
        "$vars"
        mod_loop
    done
done
SCRIPT
    local vars expected=$':\n:\n:\n'
    # A renderer from the config is responsible for its own commands.
    for vars in mod_init_dzen2_vars mod_init_lemonbar_vars; do
        expected+="$vars"$'\nmod_draw_default xdotool\n'"$vars"$'\nmod_draw_lemonbar xdotool\n'"$vars"$'\n'
    done
    assert_eq "$output" "$expected"
}

test_keyboard_renderer_dependencies() {
    export CFG_BACKEND=lemonbar
    run_module xkbd <<'SCRIPT'
com_event_run() { printf 'run\n'; }
com_util_check_dependencies() { printf '%s\n' "$@"; }
for _com_module_draw_fn in mod_draw_default MOD_XKBD_draw_lemonbar mod_draw_dzen2 mod_draw_lemonbar; do
    mod_loop
done
SCRIPT
    assert_eq "$output" $'run\nrun\nxkb-switch\nrun\nxkb-switch\nrun\n'
}

test_dependency_checks_follow_renderer() {
    ln -s "$TEST_BASH" "$TMP_DIR/bin/bash"
    ln -s "$(command -v cat)" "$TMP_DIR/bin/cat"
    # Limit only the child PATH; the test runner keeps its own tools available.
    cat > "$RESOURCE_FILE" <<'CONFIG'
CFG_BACKEND=plain
MOD_XTITLE_draw_plain() { printf "custom\n"; }
CONFIG
    local saved=$PATH
    export PATH=$TMP_DIR/bin
    run_module xtitle <<'SCRIPT'
MOD_NAME=MOD_XTITLE
mod_loop() { com_module_draw title; exit 0; }
com_module_run
SCRIPT
    assert_has "$output" custom
    run_module xkbd <<'SCRIPT'
g_xkbd_metrics=([layout]=English [capslock]=OFF)
mod_draw_default
SCRIPT
    assert_has "$output" Eng
    export PATH=$saved; rm "$TMP_DIR/bin/nolifebar-xtitle"; export PATH=$TMP_DIR/bin
    run_module xworkspaces <<'SCRIPT'
mod_init_vars
mod_draw_default
SCRIPT
    export PATH=$saved
}

# Disk statistics and uptime are files, each wait moves them one step forward.
test_disk_io_counts_512_byte_sectors_over_elapsed_time() {
    run_module disk_io <<'SCRIPT'
g_disk_io_stats_file=$TMP_DIR/diskstats
g_disk_io_uptime_file=$TMP_DIR/uptime
# uptime in hundredths, sectors read, reads (- is no device); written
# sectors are three times the read ones, writes twice the reads
steps=('100000 1000 10'
       '100050 1100 20'   # 50 KiB and 10 reads in 0.5 s
       '100050 1200 30'   # no time passed: the sample is skipped
       '100250 1500 30'   # 200 KiB and 10 reads in 2 s
       '100300 - -'       # the device is gone
       '100400 - -'
       '100500 90000 500' # back: only a new base
       '100600 90200 505'
       '100700 100 5'     # the counters started again: a new base
       '100800 300 15')
step=0
apply() {
    local uptime sectors reads
    IFS=' ' read -r uptime sectors reads <<< "${steps[step]}"
    printf '%d.%02d 0.00\n' $((uptime / 100)) $((uptime % 100)) > "$TMP_DIR/uptime"
    printf ' 8 1 sda1 7 0 7 0 7 0 7 0 0 0 0\n' > "$TMP_DIR/diskstats"
    [[ $sectors == - ]] || printf ' 8 0 sda %s 0 %s 0 %s 0 %s 0 0 0 0\n' "$reads" "$sectors" $((reads * 2)) $((sectors * 3)) >> "$TMP_DIR/diskstats"
}
mod_init_vars
c_device=sda
# /proc/uptime must be split also with another IFS from a config.
IFS=,
c_interval=.5
g_disk_io_rx_history_values=(0 0 0) g_disk_io_tx_history_values=(0 0 0)
_com_module_draw_fn=mod_draw_default
com_snapshot_emit() {
    local frame
    local shape=frame
    frame=$(mod_render; printf x)
    [[ $frame != $'\nx' ]] || shape=empty
    [[ $frame != x ]] || shape=nothing
    local -n v=g_disk_io_metric_values
    printf '%s %s|%s %s|%s\n' "${v[read]-none}" "${v[write]-none}" "${v[iops_read]-none}" "${v[iops_write]-none}" "$shape"
}
com_event_collect_wait() {
    [[ $1 == .5 ]] || exit 11
    step=$((step + 1))
    ((step < ${#steps[@]})) || exit 0
    apply
}
apply
mod_collect
SCRIPT
    local none='none none|none none' last='100 300|5 10|frame'
    assert_eq "$output" "$none|frame"$'\n100 300|20 40|frame\n100 300|20 40|frame\n100 300|5 10|frame\n'"$none|empty"$'\n'"$none|empty"$'\n'"$none|frame"$'\n'"$last"$'\n'"$last"$'\n100 300|10 20|frame\n'
}

test_disk_io_finds_a_disk_which_appears_later() {
    run_module disk_io <<'SCRIPT'
g_disk_io_stats_file=$TMP_DIR/diskstats
printf ' 253 0 vda 1 0 1 0 1 0 1 0 0 0 0\n' > "$g_disk_io_stats_file"
mod_init_vars
c_device=
com_snapshot_emit() { printf '%s|%s\n' "$c_device" "${g_disk_io_metric_values[missing]-0}"; }
com_event_collect_wait() {
    ((++waits < 2)) || exit 0
    printf ' 8 0 sda 1 0 1 0 1 0 1 0 0 0 0\n' >> "$g_disk_io_stats_file"
}
mod_collect
SCRIPT
    assert_eq "$output" $'|1\nsda|0\n'
}

# disk_io and network take flag options under the usual name and the old one.
test_additional_render_params_of_disk_io_and_network() {
    export CFG_BACKEND=dzen2 CFG_HEIGHT=24
    local module
    for module in disk_io network; do
        run_module "$module" <<'SCRIPT'
mod_init_vars
com_dzen2_draw_log_history() { printf -v "$1" history; }
com_dzen2_draw_flags() { shift 4; printf '%s\n' "$*" >&2; }
g_disk_io_show_short_metric=1 g_network_show_short_metric=1
additional_render_params=(-label OLD)
c_additional_render_params=(-label NEW)
mod_draw_dzen2 >/dev/null
SCRIPT
        assert_has "$diagnostics" '-flag_x_padding 3 -label OLD -label NEW'
    done
}

# disk_io and network draw flags of their own state and the history chart.
test_history_modules_draw_flags_and_chart() {
    export CFG_BACKEND=dzen2 CFG_HEIGHT=24
    local module label chart
    for module in disk_io:SSD:Disk network:NET:NetIO; do
        IFS=: read -r module label chart <<<"$module"
        export TEST_MODULE=$module
        run_module "$module" <<'SCRIPT'
mod_init_vars
mod_init_dzen2_draw
m=g_$TEST_MODULE
declare -n formatted=${m}_metric_formatted rx=${m}_rx_history_values
formatted=([iops_read]=SHORT [ping]=SHORT [read]=LONG [rx_60]=LONG) rx=(5000)
declare -n short=${m}_show_short_metric
short=1; mod_draw_dzen2
short=0; mod_draw_dzen2
c_visible_metrics_long=(); mod_draw_dzen2
SCRIPT
        local -a frames=()
        mapfile -t frames <<<"$output"
        assert_has "${frames[0]}" "$label"; assert_has "${frames[0]}" "$chart"
        assert_has "${frames[0]}" SHORT; assert_lacks "${frames[0]}" LONG
        assert_has "${frames[1]}" LONG
        assert_lacks "${frames[2]}" "$label"; assert_has "${frames[2]}" "$chart"
    done
}

test_cpu_bars_counts_guest_time_once() {
    run_module cpu_bars <<'SCRIPT'
g_cpu_bars_previous_stats=('cpu 0 0 0 0 0 0 0 0 0 0')
# user includes guest, nice includes guest_nice
g_cpu_bars_current_stats=('cpu 50 0 0 50 0 0 0 0 50 0')
cpu_bars_calculate_usage
printf '%s %s %s\n' "${g_cpu_bars_usage[total_perc]}" "${g_cpu_bars_usage[user_perc]}" "${g_cpu_bars_usage[virt_perc]}"
g_cpu_bars_current_stats=('cpu 30 40 0 30 0 0 0 0 10 20')
cpu_bars_calculate_usage
printf '%s %s %s %s\n' "${g_cpu_bars_usage[total_perc]}" "${g_cpu_bars_usage[nice_perc]}" "${g_cpu_bars_usage[user_perc]}" "${g_cpu_bars_usage[virt_perc]}"
SCRIPT
    assert_eq "$output" $'50 0 50\n70 20 20 30\n'
}

test_cpu_bars_popup_process_names_are_not_markup() {
    rm "$TMP_DIR/bin/awk"
    stub ps <<'SCRIPT'
printf '%s\n' 'PID COMMAND %CPU %MEM COMMAND' '42 a^ca(1,x) 1.0 2.0 /bin/a^fg(red) ^ca(1,reboot)'
SCRIPT
    run_module cpu_bars <<'SCRIPT'
c_popup_rows=13
cpu_bars_popup_render
SCRIPT
    assert_has "$output" 'a^^ca(1,x)'
    assert_has "$output" 'a^^fg(red) ^^ca(1,reboot)'
    assert_has "$output" '^ca(1, echo KILL 42)[X]^ca()'
}

test_pulse_toggle_restores_only_a_saved_volume() {
    stub pactl <<'SCRIPT'
printf '%s\n' "$*" >> "$TMP_DIR/calls"
[[ ! -f $TMP_DIR/broken ]]
SCRIPT
    run_module pulse <<'SCRIPT'
g_pulse_sink=out c_toggle_volume_min=20
click() { mod_on_action vol; printf '%s %s %s\n' "$?" "$g_pulse_volume" "$g_pulse_toggle_volume"; }
data() { mod_on_data "Volume: $1 Muted: no Sink: $2"; }
data 20 out; click   # nothing was saved: keep the volume
data 65 out; click
click                # no new data between two clicks
click
data 20 phones; click  # another device: the saved volume is not for it
: > "$TMP_DIR/broken"
data 40 out; click     # a failure changes nothing and keeps the module
SCRIPT
    assert_eq "$output" $'0 20 \n0 20 65\n0 65 65\n0 20 65\n0 20 \n0 40 \n'
    assert_file "$TMP_DIR/calls" $'set-sink-volume out 20%\nset-sink-volume out 65%\nset-sink-volume out 20%\nset-sink-volume out 20%\n'
    assert_has "$diagnostics" '[ERROR] pactl failed'
}

# The volume goes back before the panel saw the change: the record repeats the
# last delivered one and must still arrive.
test_pulse_repeated_volume_after_a_click_is_shown() {
    export CFG_BACKEND=plain MOD_NAME=MOD_PULSE
    stub nolifebar-pa-status <<< 'exec cat'
    stub pactl <<'SCRIPT'
: > "$TMP_DIR/busy"
until [[ -f $TMP_DIR/go ]]; do sleep .02; done
SCRIPT
    # The setup of this file replaced the FIFO, make it again.
    rm -f "$FIFO_FILE"; mkfifo "$FIFO_FILE"; open_fifo output "$FIFO_FILE"
    start_shell <<'SCRIPT'
exec bash "$MODULE_CORE_DIR/mod_pulse"
SCRIPT
    input $'Volume: 65 Muted: no Sink: out\n'
    expect_frame $'Vol: 65%\n'
    message vol
    await test -f "$TMP_DIR/busy"
    input $'Volume: 20 Muted: no Sink: out\nVolume: 65 Muted: no Sink: out\n'
    pause 100
    : > "$TMP_DIR/go"
    expect_line output $'Vol: 20%\n'
    expect_line output $'Vol: 65%\n'
    stop
}

test_xworkspaces_names_are_not_markup() {
    export CFG_BACKEND=dzen2
    run_module xworkspaces <<'SCRIPT'
mod_init_vars
data=$(
    g_xworkspaces_indexes=(1) g_xworkspaces_actives=(A) g_xworkspaces_urgents=(-) g_xworkspaces_names=('^ca(1,x)a') g_xworkspaces_counts=(1)
    com_snapshot_emit g_xworkspaces_indexes g_xworkspaces_actives g_xworkspaces_urgents g_xworkspaces_names g_xworkspaces_counts |
        { IFS= read -r -d '' record; printf '%s' "$record"; }
)
mod_on_data "$data" || exit 11
_com_module_draw_fn=mod_draw_default
mod_render
# The stored names, which a snapshot recording saves, stay raw.
printf '%s\n' "${g_xworkspaces_names[0]}"
SCRIPT
    assert_has "$output" '1:^^ca(1,x)a'
    assert_has "$output" $'\n^ca(1,x)a\n'
}

test_xworkspaces_wheel_without_current_wrapper() {
    run_module xworkspaces <<'SCRIPT'
mod_init_vars
c_print_current_wrapped=
c_print_action_cmd_prev='prev=%s %s' c_print_action_cmd_next='next=%s %s'
g_xworkspaces_indexes=(1 2 3 4) g_xworkspaces_names=(a b c d) g_xworkspaces_counts=(1 1 1 1)
g_xworkspaces_urgents=(- - - -) g_xworkspaces_actives=(- - A -)
mod_draw_default
SCRIPT
    [[ $output == 'next=3 prev=1 '* ]] || fail "wheel targets: $output"
}

# A newline in a name must not make a fake desktop which shifts the clicks.
test_xworkspaces_name_with_newline_stays_one_desktop() {
    local tool build=${MULTIPLEXER%/*}
    rm "$TMP_DIR/bin/xprop" # the stub of the setup
    for tool in Xvfb xprop cc; do command -v "$tool" > /dev/null || skip; done
    # Not built when configured with --disable-nolifebar-xworkspaces.
    grep -q '^nolifebar-xworkspaces\$' "$build/Makefile" || skip
    make -s -C "$build" nolifebar-xworkspaces >&2
    # xprop cannot write a list of names with their NUL bytes.
    cc -o "$TMP_DIR/setnames" -x c - -lX11 <<'SOURCE'
#include <X11/Xlib.h>
#include <X11/Xatom.h>
#include <stdio.h>
int main(void) {
    Display *d = XOpenDisplay(NULL);
    unsigned char names[256];
    int len = fread(names, 1, sizeof names, stdin);
    XChangeProperty(d, DefaultRootWindow(d), XInternAtom(d, "_NET_DESKTOP_NAMES", False),
                    XInternAtom(d, "UTF8_STRING", False), 8, PropModeReplace, names, len);
    /* An empty window list, xprop cannot set one with this type. */
    XChangeProperty(d, DefaultRootWindow(d), XInternAtom(d, "_NET_CLIENT_LIST_STACKING", False),
                    XA_WINDOW, 32, PropModeReplace, NULL, 0);
    return XCloseDisplay(d);
}
SOURCE

    start_shell <<'SCRIPT'
exec Xvfb -displayfd 1 -screen 0 320x200x24 -nolisten tcp -noreset 2>/dev/null
SCRIPT
    read_line "$proc.out" 10000
    export DISPLAY=:${line%$'\n'}
    xprop -root -f _NET_NUMBER_OF_DESKTOPS 32c -set _NET_NUMBER_OF_DESKTOPS 2
    xprop -root -f _NET_CURRENT_DESKTOP 32c -set _NET_CURRENT_DESKTOP 0
    printf 'work\n2 A - 1 fake\r\t\0second\0' | "$TMP_DIR/setnames"
    start_shell <<SCRIPT
exec "$build/nolifebar-xworkspaces"
SCRIPT
    expect_line "$proc.out" $'1 A - 0 work 2 A - 1 fake  \n'
    expect_line "$proc.out" $'2 - - 0 second\n'
    signal TERM
    printf '%s\n' '1 A - 0 work 2 A - 1 fake' '2 - - 0 second' '' > "$TMP_DIR/desktops"
    stub nolifebar-xworkspaces <<< 'exec cat "$TMP_DIR/desktops"'

    local backend
    for backend in dzen2 lemonbar; do
        export CFG_BACKEND=$backend
        run_module xworkspaces <<'SCRIPT'
mod_init_vars
mod_init_${CFG_BACKEND}_vars
c_show_empty=1
exec {_com_event_wait_fd}</dev/null
mod_on_data "$(mod_collect | { IFS= read -r -d '' record; printf '%s' "$record"; })" || exit 11
_com_module_draw_fn=mod_draw_$CFG_BACKEND
[[ $CFG_BACKEND == lemonbar ]] || _com_module_draw_fn=mod_draw_default
mod_render
SCRIPT
        assert_has "$output" 'set_desktop 0'
        assert_has "$output" 'set_desktop 1'
        assert_lacks "$output" 'set_desktop 2'
    done
}

test_battery_default_is_the_first_present_one() {
    run_module battery <<'SCRIPT'
mod_init_vars
c_battery_path=$TMP_DIR/batteries
mkdir -p "$c_battery_path/BAT1"
printf '42\n' > "$c_battery_path/BAT1/capacity"
com_snapshot_emit() { printf '%s %s\n' "${g_battery_info[missing]}" "${g_battery_info[capacity]-none}"; }
com_event_collect_wait() { exit 0; }
(mod_collect)
# A configured device is never replaced.
c_battery_device=BAT0
(mod_collect)
# No battery at all, with nullglob from a config.
c_battery_device= c_battery_path=$TMP_DIR
shopt -s nullglob
(mod_collect)
SCRIPT
    assert_eq "$output" $'0 42\n1 none\n1 none\n'
}

run_tests
