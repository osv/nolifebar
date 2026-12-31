#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"

lemonbar_setup() {
    local tool
    for tool in xdotool xmonadctl nolifebar-xworkspaces nolifebar-kbd nolifebar-xtitle \
                xprop nvidia-smi cava pactl nolifebar-pa-status; do
        stub "$tool" </dev/null
    done
    RESOURCE_FILE="$CORE/cfg-lemonbar.rc"
    source "$CORE/functions"
    source "$RESOURCE_FILE"
    assert_eq "$CFG_BACKEND" lemonbar
    com_backend_load
    com_util_build_replace_file
}
TEST_SETUP=lemonbar_setup

test_replacements_cannot_create_clicks() {
    local entry value
    # Include the fallback theme. The replacer trims values after the first
    # colon and applies them even to text coming from window titles.
    while IFS= read -r entry; do
        [[ $entry != '#'* && $entry == *:* ]] || continue
        value=${entry#*:}
        value=${value#"${value%%[![:space:]]*}"}
        [[ -n $value ]] || fail "empty replacement: $entry"
        [[ $value != '{'* ]] || fail "replacement starts with a brace: $entry"
        assert_lacks "$value" '%{A'
    done < "$CFG_REPLACER_FILE"
}

# Select renderers through the real module lifecycle, without collectors or X.
render_module() (
    local module=$1 scenario=$2 data=$TEST_ROOT/test/visual/data
    local FIFO_FILE=$TMP_DIR/out_$module # click commands carry the module name
    local MOD_CLICK=@$module MOD_NAME=MOD_${module^^} sample_line='' file i sink
    source <(module_definitions "$module")
    mod_init_draw() { :; } # No host device probes or chart setup.
    mod_loop() {
        if [[ $scenario == empty ]]; then
            if [[ $module == xworkspaces ]]; then mod_render
            else com_module_draw '' '' ''; fi
            exit 0
        fi
        [[ $_com_module_draw_fn == @(mod_draw_lemonbar|mod_draw_frame_lemonbar|mod_draw_default) ]] || fail "$module: $_com_module_draw_fn"
        [[ $_com_module_draw_fn != mod_draw_default || $module == xtitle ]] || fail "$module has no lemonbar renderer"
        for file in "$data/$scenario/$module.lemonbar.bash" "$data/$scenario/$module.bash" "$data/normal/$module.lemonbar.bash" "$data/normal/$module.bash"; do
            if [[ -f $file ]]; then source "$file"; break; fi
        done
        case $module in
            xtitle)
                if [[ $scenario == alert ]]; then sample_line='%{A:reboot:}👾%{A}'; fi
                if [[ $scenario == worst ]]; then repeat 👾 100 sample_line; fi
                sample_line=$(printf '%s\n' "$sample_line" | xtitle_truncate_text "$c_ellipsis" "$c_max_length")
                ;;
            cava_*)
                assert_eq "$c_height" 7
                assert_eq "$g_shared_cava_frame_mode" 1
                if [[ $module == cava_out ]]; then assert_eq "$c_bars" 12; else assert_eq "$c_bars" 6; fi
                if [[ $scenario == alert ]]; then repeat '7;' "$c_bars" sample_line; fi
                ;;
            cpu_bars)
                if [[ $scenario != normal ]]; then g_cpu_bars_usage[total_perc]=99; fi
                cpu_bars_build_draw_args
                ;;
            disk_io)
                if [[ $scenario != normal ]]; then
                    g_disk_io_metric_values[iops_write]=2100
                    g_disk_io_metric_alerts[iops_write]=ON
                fi
                ;;
            time) com_module_draw 12:34; exit 0 ;;
        esac
        if [[ $scenario == worst ]]; then
            case $module in
                xworkspaces)
                    for ((i=0; i<64; i++)); do
                        g_xworkspaces_indexes[i]=$((i+1))
                        g_xworkspaces_counts[i]=1
                        g_xworkspaces_actives[i]=-
                        repeat 👾 40 'g_xworkspaces_names[i]'
                    done
                    g_xworkspaces_actives[63]=A ;;
                xmonad)
                    repeat 👾 100 'g_xmonad_state[layout]'
                    repeat 👾 100 'g_xmonad_state[position]' ;;
                pulse)
                    repeat s 255 sink
                    sample_line="Volume: 100 Muted: no Sink: $sink" ;;
                xkbd) g_xkbd_metrics[capslock]=ON ;;
                mem) g_mem_stats[mem_used_swap]=${g_mem_stats[mem_swap_total]} ;;
                battery) g_battery_info[status]=Charging ;;
            esac
        fi
        if [[ -n $sample_line ]]; then mod_on_data "$sample_line"; fi
        mod_render
        exit 0
    }
    com_module_run
)

check_color_changes() {
    local module=$1 remaining=$2 previous='' color='%\{F([^}]+)\}'
    while [[ $remaining =~ $color ]]; do
        [[ ${BASH_REMATCH[1]} != "$previous" ]] || fail "$module repeats ${BASH_REMATCH[0]}"
        previous=${BASH_REMATCH[1]}
        remaining=${remaining#*"${BASH_REMATCH[0]}"}
    done
}

panel_frame() {
    local module scenario empty_modules=" ${*:2} "
    MAIN_format_template > "$TMP_DIR/template"
    for module in "${CFG_MODULES[@]}"; do
        scenario=$1
        [[ $empty_modules != *" $module "* ]] || scenario=empty
        render_module "$module" "$scenario" > "$TMP_DIR/out_$module" 2>"$TMP_DIR/log"
        file_text "$TMP_DIR/out_$module"
        assert_lacks "$text" '^'
        check_color_changes "$module" "$text"
        if [[ $scenario == empty ]]; then
            assert_eq "$text" $'\n'
        else
            [[ $text == ?*$'\n' ]] || fail "$module: missing frame"
        fi
        assert_lacks "${text%$'\n'}" $'\n'
    done
    start_shell <<'SCRIPT'
exec "$MULTIPLEXER" "$TMP_DIR/template" "$TMP_DIR"/out_*
SCRIPT
    read_line "$proc.out"
    stop
    frame=$(printf '%s' "$line" | "${REPLACER_BIN:-$TEST_ROOT/bin/nolifebar-replacer}" "$CFG_REPLACER_FILE")
    assert_lacks "$frame" '^'
    assert_has "$frame" '%{r}'
    assert_lacks "$frame" '<'
    local markup='%\{[^}]*\}'
    plain_frame=$frame
    while [[ $plain_frame =~ $markup ]]; do plain_frame=${plain_frame/"${BASH_REMATCH[0]}"/}; done
}

# The 231-character normal fixture measured 936 + 1020 px on X. Subtract
# the old 18 one-pixel CAVA gaps and account for changed Terminus cells.
check_normal_width() {
    local width=$((936 + 1020 - 18 + 8 * (${#plain_frame} - 231)))
    ((width <= 1920)) || fail "normal panel needs about $width px"
}

# Render desktops given as "active urgent window-count" triples.
render_workspaces() (
    local MOD_NAME=MOD_XWORKSPACES show_empty=$1
    shift
    source <(module_definitions xworkspaces)
    mod_loop() {
        local desktop i=0
        c_show_empty=$show_empty
        c_show_index=${show_index:-1}
        for desktop in "${desktops[@]}"; do
            read -r 'g_xworkspaces_actives[i]' 'g_xworkspaces_urgents[i]' 'g_xworkspaces_counts[i]' <<< "$desktop"
            g_xworkspaces_indexes[i]=$((i+1))
            g_xworkspaces_names[i]=${desktop_name:-w$((i+1))}
            ((++i))
        done
        mod_render
        exit 0
    }
    local -a desktops=("$@")
    com_module_run 2>"$TMP_DIR/log"
)

# Strip the wheel and click areas so that only the look remains.
workspace_look() {
    local text markup='%\{A([1-5]:[^}]*)?\}'
    text=$(render_workspaces "$@")
    while [[ $text =~ $markup ]]; do text=${text/"${BASH_REMATCH[0]}"/}; done
    printf '%s' "$text"
}

test_workspace_states() {
    local with='- - 1' empty='- - 0' urgent='- U 1'

    # Selected with windows; not selected with windows, empty and urgent.
    assert_eq "$(workspace_look 0 'A - 1' "$with" "$empty" "$urgent")" \
        '%{B<BAR3>} %{F<BG>}1:w1 %{B-} %{F<FG>}2:w2  %{F<BAR1>}4:w4 %{F<FG>}'
    # Selected and empty, last on the line: background and colour are reset.
    assert_eq "$(workspace_look 0 "$with" "$empty" 'A - 0')" \
        ' %{F<FG>}1:w1 %{B<WIDGET_INACTIVE>} %{F<BG>}3:w3 %{B-}%{F<FG>}'
    # Selected and urgent, with or without windows.
    local count
    for count in 0 1; do
        assert_eq "$(workspace_look 0 "A U $count" "$with")" \
            '%{B<BAR1>} %{F<BG>}1:w1 %{B-} %{F<FG>}2:w2 '
    done
    # Empty desktops appear in grey when c_show_empty is set.
    assert_eq "$(workspace_look 1 'A - 1' "$empty" "$empty" "$with" '- U 0')" \
        '%{B<BAR3>} %{F<BG>}1:w1 %{B-} %{F<WIDGET_INACTIVE>}2:w2  3:w3  %{F<FG>}4:w4  %{F<BAR1>}5:w5 %{F<FG>}'
}

test_workspace_names_stay_literal() {
    local desktop_name='%{A:x:}' show_index
    assert_eq "$(workspace_look 0 'A - 1')" '%{B<BAR3>} %{F<BG>}1:% {A:x:} %{B-}%{F<FG>}'
    show_index=0
    assert_eq "$(workspace_look 0 'A - 1')" '%{B<BAR3>} %{F<BG>}% {A:x:} %{B-}%{F<FG>}'
}

test_workspace_limit_keeps_the_active_one() {
    local show_empty i output
    local -a desktops=()
    for ((i=0; i<20; i++)); do desktops+=('- - 0'); done
    desktops+=('A - 0')
    for show_empty in 0 1; do
        output=$(workspace_look "$show_empty" "${desktops[@]}")
        assert_has "$output" '%{B<WIDGET_INACTIVE>} %{F<BG>}21:w21 %{B-}'
        if ((show_empty)); then
            assert_has "$output" ' 15:w15 '
            assert_lacks "$output" '16:w16'
        else
            assert_lacks "$output" '1:w1 '
        fi
    done
}

test_normal_frame_and_clicks() {
    panel_frame normal
    check_normal_width
    assert_lacks " ${CFG_MODULES[*]} " ' ua_alerts '
    assert_has "$frame" '%{A5:xdotool set_desktop 2:}%{A4:xdotool set_desktop 0:}'
    assert_has "$frame" '1:DEV %{A}%{B#c6a0f6}%{A1:xdotool set_desktop 1:} %{F#24273a}2:WWW %{A}%{B-}%{A1:xdotool set_desktop 3:} %{F#cad3f5}4:DOC'
    assert_lacks "$frame" '3:SYS'
    assert_has "$frame" '%{A1:xmonadctl default-layout:}%{A4:xmonadctl next-layout:}%{A5:xmonadctl prev-layout:}floats'
    assert_has "$frame" '👾 Заголовок окна: Window title, 01…%{r}'
    local label
    for label in cpu:cpu_bars mem:mem gpu:nvidia; do
        assert_has "$frame" "%{A3:@${label#*:} popup:}%{F#6e738d}${label%:*}"
    done
    assert_has "$frame" "%{A3:@network popup:}%{F#cad3f5} 12%{F#6e738d}↓%{F#cad3f5} 12%{F#6e738d}↑ %{F#cad3f5} 48ms"
    assert_has "$frame" 'cpu %{F#cad3f5} 9%'
    assert_has "$frame" 'mem %{F#cad3f5}23%'
    assert_lacks "$frame" swap
    assert_has "$frame" 'gpu %{F#cad3f5}42% 55°'
    assert_has "$frame" 'ssd %{F#cad3f5} 11   0'
    assert_has "$frame" "%{A1:pactl set-sink-mute 'test-sink' toggle:}%{A4:pactl set-sink-volume 'test-sink' +5%:}%{A5:pactl set-sink-volume 'test-sink' -5%:}%{A3:@pulse vol:}"
    assert_has "$frame" 'vol %{F#cad3f5}55%'
    assert_has "$frame" "%{F#c6a0f6}%{A1:@cava_out pause:}██▇▄▆▅▂▂▂▂▂▃%{A}  %{F#eed49f}%{A1:@cava_in pause:}▁▁▂▃▃▁%{A}%{F#cad3f5}"
    assert_has "$frame" "%{A1:@battery popup:}%{F#6e738d}bat %{F#cad3f5}100%"
    assert_has "$frame" '%{A1:xkb-switch -n:}Eng%{A}'
    assert_lacks "$frame" CAPS
    assert_has "$frame" "%{A1:@time fmt:}%{A3:@time popup:}12:34%{A}%{A}"
}

test_alert_frame_and_literal_title() {
    panel_frame alert
    assert_has "$frame" '%{F#ed8796}6:CHAT'
    assert_has "$frame" '1/2 +3 float M-x'
    assert_has "$frame" '% {A:reboot:}👾% {A}%{r}'
    assert_lacks "$frame" '%{A:reboot:}'
    assert_has "$frame" '%{F#ed8796}9500%{F#6e738d}↓ %{F#ed8796}2500%{F#6e738d}↑'
    assert_has "$frame" '%{F#ed8796}950ms'
    assert_has "$frame" 'cpu %{F#ed8796}99%'
    assert_has "$frame" 'mem %{F#ed8796}95%'
    assert_has "$frame" 'swap %{F#ed8796}90%'
    assert_has "$frame" 'gpu %{F#ed8796}99% 83°'
    assert_has "$frame" 'ssd %{F#cad3f5} 11 %{F#ed8796}2100'
    assert_has "$frame" '%{F#6e738d}vol mute'
    local peak
    repeat '█' 12 peak
    assert_has "$frame" "$peak"
    assert_has "$frame" 'bat %{F#ed8796} 5%%{A}%{F#cad3f5}'
    assert_has "$frame" '%{F#ed8796}CAPS'
}

test_cava_has_one_click_and_uninterrupted_glyphs() {
    local module output bars pause
    for module in cava_out cava_in; do
        pause="%{A1:@$module pause:}"
        output=$(render_module "$module" normal 2>"$TMP_DIR/log")
        bars=${output#"$pause"}
        bars=${bars%'%{A}'}
        assert_lacks "$bars" '%{'
        assert_eq "$output" "$pause$bars%{A}"
    done
}

test_gpu_mixed_alerts() {
    source <(module_definitions nvidia)
    local -A g_nvidia_metric_values=([utilization.gpu]=95 [temperature.gpu]=55)
    local -A g_nvidia_metric_alerts=([utilization.gpu]=ON [temperature.gpu]=OFF)
    assert_has "$(mod_draw_lemonbar)" 'gpu %{F<BAR1>}95% %{F<FG>}55°'
}

test_inclusive_thresholds() {
    local value color output
    for value in 89 90; do
        if ((value == 90)); then color='<BAR1>'; else color='<FG>'; fi
        output=$(source <(module_definitions cpu_bars); mod_init_lemonbar_vars; mod_draw_lemonbar '' '' "$value")
        assert_has "$output" "cpu %{F$color}$value%"
        output=$(
            source <(module_definitions mem)
            mod_init_lemonbar_vars
            g_mem_stats=([mem_swap_total]=100 [used_percentage]=$value [mem_used_swap]=$value)
            mod_draw_lemonbar
        )
        assert_has "$output" "mem %{F$color}$value%"
        assert_has "$output" "swap %{F$color}$value%"
    done
}

test_optional_modules_leave_one_separator() {
    panel_frame normal nvidia battery
    assert_has "$plain_frame" 'mem 23%   ssd'
    assert_has "$plain_frame" '▁▁▂▃▃▁   Eng'
}

test_empty_renderers_leave_no_labels() {
    panel_frame empty
    assert_eq "${plain_frame// /}" ''
}

test_frame_limits() {
    panel_frame worst
    assert_has "$frame" '%{A5:xdotool set_desktop 0:}%{A4:xdotool set_desktop 62:}'
    assert_has "$frame" '%{B#c6a0f6}%{A1:xdotool set_desktop 63:} %{F#24273a}64:👾'
    assert_has "$frame" 'swap %{F#ed8796}100%'
    assert_has "$frame" 'bat %{F#cad3f5}100%+'
    local LC_ALL=C open close
    open=${frame//%\{A[1-5]:/x}
    close=${frame//%\{A\}/x}
    local areas=$(( (${#frame} - ${#open}) / 4 ))
    printf 'lemonbar frame: %d bytes, %d click areas\n' "${#frame}" "$areas"
    ((${#frame} <= 4095 && areas > 0 && areas <= 64)) || fail 'lemonbar frame exceeds limits'
    assert_eq "$areas" "$(( (${#frame} - ${#close}) / 3 ))"
}

test_layout_commands_and_colons() {
    local output
    # The stub from the setup must not make xmonadctl available.
    output=$(
        source <(module_definitions xmonad)
        type() { [[ $1 != xmonadctl ]] && builtin type "$@"; }
        c_layout_click_cmd='echo a:b' c_layout_wheel_up_cmd='xmonadctl next-layout' c_layout_wheel_down_cmd=''
        g_xmonad_state=([layout]='tall')
        mod_init_lemonbar_draw
        mod_draw_lemonbar
    )
    assert_eq "$output" '%{A1:echo a\:b:}tall%{A}'
    output=$(source <(module_definitions pulse); mod_draw_lemonbar 50 no sink:0)
    assert_has "$output" "'sink\:0' toggle"
}

# Lemonbar rejects X11 colour names, both in its options and in markup.
test_theme_bar_colors_are_hex() {
    stub lemonbar <<'SCRIPT'
printf '%s\n' "$@" > "$TMP_DIR/args"
SCRIPT
    local theme hex='#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})'
    local colors=$'-B\n'$hex$'\n-F\n'$hex$'\n'
    for theme in "${THEMES[@]}"; do
        CFG_REPLACE_TXT=${!theme}
        com_util_build_replace_file
        com_lemonbar_start </dev/null
        file_text "$TMP_DIR/args"
        [[ $text =~ $colors ]] || fail "$theme: bar colours are not hex: $text"
    done
    assert_lacks "$text" $'\n-d\n'
    com_lemonbar_start -d </dev/null    # the window with key hints
    file_text "$TMP_DIR/args"
    assert_has "$text" $'\n-d\n'
}

# "@" commands are printed for the panel by the shell itself.
test_module_clicks_start_no_process() {
    command -v strace >/dev/null && strace -o /dev/null true 2>/dev/null || skip
    stub stdbuf <<'SCRIPT'
shift
exec "$@"
SCRIPT
    stub lemonbar <<'SCRIPT'
for ((i=0; i<$CLICKS; i++)); do printf '@mem %s\n' "$i"; done
SCRIPT
    { printf '%s\n' "source \"$CORE/functions\"" 'com_backend_load' 'com_lemonbar_start'; } > "$TMP_DIR/bar.bash"
    local count line processes=() output
    for count in 1 20; do
        output=$(CLICKS=$count strace -f -e trace=process -o "$TMP_DIR/trace" "$TEST_BASH" "$TMP_DIR/bar.bash")
        assert_has "$output" "@mem $((count-1))"
        local n=0
        while IFS= read -r line; do
            case $line in *'clone'*'('*|*'fork('*|*'execve('*) n=$((n+1)) ;; esac
        done < "$TMP_DIR/trace"
        processes+=("$n")
    done
    assert_eq "${processes[1]}" "${processes[0]}"
}

test_bar_launch_and_independent_clicks() {
    stub stdbuf <<'SCRIPT'
printf '%s\n' "$1" > "$TMP_DIR/buffering"
shift
exec "$@"
SCRIPT
    stub lemonbar <<'SCRIPT'
printf '%s\n' "$@" > "$TMP_DIR/args"
printf '%s\n' "$$" > "$TMP_DIR/bar-pid"
printf '%s\n' '[[ /dev/null -ef /proc/self/fd/0 ]] && read -r text < "$AUDIT_DIR/gate" && echo "$text" > "$TMP_DIR/result"' \
              'echo second > "$AUDIT_DIR/gate"'
exec cat > "$TMP_DIR/input"
SCRIPT
    mkfifo "$TMP_DIR/gate"
    local config=$TMP_DIR/${TMP_DIR##*/}.rc
    runtime_dir=/tmp/nolifebar--${config##*/}
    cat > "$config" <<'CONFIG'
source "$MODULE_CORE_DIR/cfg-lemonbar.rc"
# Use the shipped template and broker. Only the title source needs X.
CFG_MODULES=(xtitle)
nolifebar-xtitle() {
    printf '%s\n' '<LB_RIGHT> %<X>{A:cmd:} %{A:cmd:}👾%{A}'
    exec sleep 60
}
CONFIG
    unset DISPLAY
    export AUDIT_DIR=$TMP_DIR
    start_shell <<SCRIPT
exec "\$TEST_BASH" "\$TEST_ROOT/bin/nolifebar-start" "$config" > "\$TMP_DIR/log" 2>&1
SCRIPT
    expect_file "$runtime_dir/input" '%{r} %<X>{A:cmd:} % {A:cmd:}👾…%{r}'
    expect_file_eq "$runtime_dir/result" $'second\n'
    local bar_pid=$(<"$runtime_dir/bar-pid")
    stop
    await process_stopped "$bar_pid"
    file_text "$runtime_dir/input"
    assert_lacks "$text" '%{A:cmd:}'
    assert_file "$runtime_dir/buffering" $'-i0\n'
    assert_file "$runtime_dir/args" $'-a\n64\n-g\nx30\n-B\n#24273a\n-F\n#cad3f5\n-f\nTerminus:size=12\n-f\nNoto Sans:size=10\n-f\nNoto Color Emoji:size=9\n'
}

run_tests
