#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"
TEST_SETUP=functions_setup
functions_setup() { source "$MODULE_CORE_DIR/functions"; }

test_apply_dictionary_value_format() {
    local -A target_kv=() source_kv=([apple]=5 [carrot]=2 [banana]=7)
    local -A format_kv=([apple]='Number of apples: %d' [carrot]='Number of carrots: %d')
    com_util_apply_dictionary_value_format target_kv source_kv format_kv
    assert_eq "${target_kv[apple]}" 'Number of apples: 5'
    assert_eq "${target_kv[carrot]}" 'Number of carrots: 2'
    assert_eq "${target_kv[banana]}" 7
}
test_update_threshold() {
    local -A result_kv=() data_kv=([sensor1]=51 [sensor2]=49 [sensor3]=anc [sensor4]=10)
    local -A threshold_kv=([sensor1]=50 [sensor2]=50 [sensor3]=75)
    com_util_update_threshold result_kv data_kv threshold_kv
    assert_eq "${result_kv[sensor1]}" ON
    assert_eq "${result_kv[sensor2]}" OFF
    assert_eq "${result_kv[sensor3]}" OFF
}
test_is_array() {
    local -a array_var=(1 2 3)
    local string_var='not an array'
    com_util_is_array array_var
    assert_fails com_util_is_array string_var
}
test_is_array_not_empty() {
    local -a non_empty_array=(1 2 3) empty_array=()
    local string_var='not an array'
    com_util_is_array_not_empty non_empty_array
    assert_fails com_util_is_array_not_empty empty_array
    com_util_is_array_not_empty string_var
}
test_create_log_scale() {
    local -a scale_points
    com_util_create_log_scale scale_points 10 1000 5
    assert_eq "${scale_points[*]}" '10 32 100 316 1000'
}
test_find_scale_point() {
    local -a scale_points=(1 10 100 1000)
    local value expected result pair
    for pair in 15:2 100:3 1000:4 1001:4; do
        value=${pair%:*}; expected=${pair#*:}
        com_util_find_scale_point result scale_points "$value"
        assert_eq "$result" "$expected"
    done
}
test_ceil_division() {
    local result
    com_util_ceil_division result 5 2; assert_eq "$result" 3
    com_util_ceil_division result 4 2; assert_eq "$result" 2
}
test_bytes_to_gigabytes_rounded() {
    local pair result
    for pair in 1153433600:1.1 1127428916:1.1 1127428915:1.0 1234567890:1.1 1073741824:1.0 536870912:0.5 1610612736:1.5 0:0; do
        com_util_bytes_to_gigabytes_rounded result "${pair%:*}"
        assert_eq "$result" "${pair#*:}"
    done
}

# A breaking rename: the libraries expose only the new API, with no aliases.
test_public_api() (
    CFG_BACKEND=dzen2 com_backend_load
    source "$MODULE_CORE_DIR/sc.functions"
    local pair old_name new_name
    local -a renamed=(
        mod_run:com_module_run
        mod_draw:com_module_draw
        mod_events:com_event_run
        mod_set_timer:com_event_set_timer
        mod_collect_wait:com_event_collect_wait
        mod_register_collector:com_event_register_collector
        mod_split:com_util_str_split
        mod_fields:com_util_str_split_fields
        mod_snapshot_emit:com_snapshot_emit
        mod_snapshot_read:com_snapshot_read
        mod_stop_tree:_com_event_stop_tree
        mod_collector_cleanup:_com_event_collector_cleanup
        mod_event_read_bytes:_com_event_read_bytes
        mod_event_dispatch:_com_event_dispatch
        handle_sigusr2:shared_cava_handle_sigusr2
        generate_color_variables:com_util_generate_color_variables
        check_dependencies:com_util_check_dependencies
        build_replace_file:com_util_build_replace_file
        is_array:com_util_is_array
        is_array_not_empty:com_util_is_array_not_empty
        apply_dictionary_value_format:com_util_apply_dictionary_value_format
        update_threshold:com_util_update_threshold
        extract_param_value:com_util_extract_param_value
        create_log_scale:com_util_create_log_scale
        find_scale_point:com_util_find_scale_point
        ceil_division:com_util_ceil_division
        bytes_to_gigabytes_rounded:com_util_bytes_to_gigabytes_rounded
        cpu_get_adaptive_bar_params:com_util_cpu_get_adaptive_bar_params
        x11_get_mouse_position:com_x11_get_mouse_position
        x11_get_good_tooltip_position:com_x11_get_good_tooltip_position
        dzen2_draw_stacked_bar:com_dzen2_draw_stacked_bar
        dzen2_draw_h_stacked_bars:com_dzen2_draw_h_stacked_bars
        dzen2_draw_centered_bars:com_dzen2_draw_centered_bars
        dzen2_draw_flags:com_dzen2_draw_flags
        sc_select_renderer:shared_cava_select_renderer
        sc_run_cava_and_print_to_file:shared_cava_run_cava_and_print_to_file
        sc_exec_cava:shared_cava_exec_cava
        sc_start_cava:shared_cava_start_cava
        sc_stop_cava:shared_cava_stop_cava
        sc_apply_control:shared_cava_apply_control
    )
    for pair in "${renamed[@]}"; do
        old_name=${pair%%:*}; new_name=${pair#*:}
        if declare -F "$old_name" >/dev/null || ! declare -F "$new_name" >/dev/null; then
            printf 'Invalid API migration: %s -> %s\n' "$old_name" "$new_name" >&2
            exit 1
        fi
    done
)

# One xdotool call gives the mouse and the screen; the window stays on screen.
test_tooltip_position() {
    stub xdotool <<'SCRIPT'
[[ $LC_ALL == C ]] || exit 1
printf '%s\n' "$*" >> "$TMP_DIR/calls"
printf 'X=%s\nY=%s\nSCREEN=0\nWINDOW=1\nWIDTH=1920\nHEIGHT=1080\n' "$MOUSE_X" "$MOUSE_Y"
SCRIPT
    local x y
    local -x LC_ALL=C.UTF-8
    CFG_HEIGHT=30
    export MOUSE_X=960 MOUSE_Y=500
    com_x11_get_good_tooltip_position x y 300 200
    assert_eq "$x $y" '810 500'
    MOUSE_X=1919 MOUSE_Y=1079
    com_x11_get_good_tooltip_position x y 300 200
    assert_eq "$x $y" '1590 850'
    MOUSE_X=0 MOUSE_Y=0
    com_x11_get_good_tooltip_position x y 300 200
    assert_eq "$x $y" '30 30'
    assert_eq "$(sort -u "$TMP_DIR/calls")" 'getmouselocation --shell getdisplaygeometry --shell'
    assert_eq "$(grep -c . "$TMP_DIR/calls")" 3
    stub xdotool <<< 'exit 1'
    assert_fails com_x11_get_good_tooltip_position x y 300 200 2> "$TMP_DIR/error"
}

# Names declared by the local statements of a function, from `declare -f`.
local_names() {
    declare -f "$1" | LC_ALL=C awk '/^[ \t]*(local|declare) / {
        sub(/^[ \t]*(local|declare) /, "")
        gsub(/"[^"]*"|\047[^\047]*\047/, "")
        while (gsub(/\$?\([^()]*\)|\$\{[^{}]*\}/, "")) {}
        sub(/;.*/, "")
        for (i = 1; i <= NF; i++) {
            sub(/=.*/, "", $i)
            if ($i ~ /^[A-Za-z_]/) print $i
        }
    }'
}

# A local of a library function is visible to everything it calls, so a result
# written to the same name is lost. Prefixes must differ between functions.
# _com_event_input_fd is shared state that one function redeclares.
test_local_prefixes() (
    shopt -s extdebug
    local backend fn info name prefix body takes_name checked=0
    local -A owner=()
    for backend in dzen2 lemonbar; do
        CFG_BACKEND=$backend com_backend_load
        source "$MODULE_CORE_DIR/sc.functions"
        while read -r _ _ fn; do
            info=$(declare -F "$fn")
            [[ $info == *" $MODULE_CORE_DIR/"* ]] || continue
            body=$(declare -f "$fn") takes_name=0
            [[ $body != *@(local -n |declare -n |declare -p \$|printf -v \"\$|mapfile -t \"\$)* ]] || takes_name=1
            while read -r name; do
                [[ $name != @(IFS|LC_ALL|_com_event_input_fd) ]] || continue
                if [[ $name =~ ^(_[a-z]{2,4}_). && $name != _com_* ]]; then
                    prefix=${BASH_REMATCH[1]}
                    [[ ${owner[$prefix]:-$fn} == "$fn" ]] ||
                        fail "prefix $prefix: ${owner[$prefix]} and $fn" || exit 1
                    owner[$prefix]=$fn
                    ((++checked))
                elif ((takes_name)) || [[ $name == _* ]]; then
                    fail "$fn: local $name needs a short prefix" || exit 1
                fi
            done < <(local_names "$fn")
        done < <(declare -F)
    done
    # The parser found the locals, among them the last of a long statement.
    ((checked > 200)) || fail "only $checked locals found" || exit 1
    # The last name is on a later line than the other locals of the codec.
    assert_has " $(local_names com_snapshot_read | tr '\n' ' ') " ' _read_wanted '
)

# Use caller names that used to collide with helper locals and loop indices.
test_helper_scope() (
    CFG_BACKEND=dzen2 com_backend_load
    local i=sentinel key=sentinel dep=sentinel offset=sentinel w=sentinel p=sentinel
    local width=sentinel height=sentinel value=sentinel suffix=sentinel prefix=sentinel
    local -a values=(1 2) colors=(red blue) fields=()
    local -A target=() source=([sensor]=7) format=([sensor]='%02d') thresholds=([sensor]=5)
    com_util_generate_color_variables
    com_util_check_dependencies bash
    com_util_apply_dictionary_value_format target source format
    [[ ${target[sensor]} == 07 ]] || exit 1
    com_util_update_threshold target source thresholds
    [[ ${target[sensor]} == ON ]] || exit 1
    com_util_str_split fields 'one,,three,' ,
    [[ ${#fields[@]} == 4 && ${fields[1]} == '' && ${fields[3]} == '' ]] || exit 1
    com_util_str_split_fields fields ' one  two '
    [[ ${fields[*]} == 'one two' ]] || exit 1
    com_dzen2_draw_stacked_bar width -values 20,30 -fg_colors red,blue
    [[ $width == '^ib(1)'* ]] || exit 1
    com_dzen2_draw_h_stacked_bars height -values 10,20 -bar_params '2,1 3,2'
    [[ $height == *'^ib(1)'* ]] || exit 1
    com_dzen2_draw_centered_bars value values values -max_value 10
    [[ $value == '^ib(1)'* && ${values[*]} == '1 2' ]] || exit 1
    local -A dictionary_ref=([sensor]=ON) dictionary_short_names_ref=([sensor]=GPU)
    local -a keys_to_render_ref=(sensor)
    local res
    com_dzen2_draw_flags res dictionary_short_names_ref dictionary_ref keys_to_render_ref
    [[ $res == *GPU* && ${dictionary_ref[sensor]} == ON ]] || exit 1
    com_util_ceil_division value 7 2
    [[ $value == 4 ]] || exit 1
    local -a scale_points_ref=(2 5 10)
    com_util_find_scale_point value scale_points_ref 4
    [[ $value == 1 ]] || exit 1
    [[ $i == sentinel && $key == sentinel && $dep == sentinel && $offset == sentinel &&
       $w == sentinel && $p == sentinel && $suffix == sentinel && $prefix == sentinel ]] || exit 1
)

test_str_split() {
    local -a fields
    local separator text
    # One character, whitespace and longer separators keep every field.
    for separator in , ' ' $'\n' $'\r' $'\v' $'\f' '::' '*' '\' 'ї'; do
        text="${separator}a*${separator}${separator}?b${separator}"
        [[ $separator != '*' ]] || text="${separator}a?${separator}${separator}?b${separator}"
        com_util_str_split fields "$text" "$separator"
        assert_eq "${#fields[@]} ${fields[0]}|${fields[2]}|${fields[4]}" '5 ||'
        assert_eq "${fields[3]}" '?b'
    done
    com_util_str_split fields '' ,
    assert_eq "${#fields[@]}:${fields[0]}" '1:'
    assert_fails com_util_str_split fields a ''
    com_util_str_split_fields fields $' \ta*\r\n  [b]\v\f? '
    assert_eq "${#fields[@]} ${fields[*]}" '3 a* [b] ?'
    com_util_str_split_fields fields '   '
    assert_eq "${#fields[@]}" 0
    assert_lacks "$-" f
    assert_eq "$IFS" $' \t\n'
}

# Only the file of the selected backend is loaded.
test_backend_load() {
    local backend expected loaded name
    for backend in plain dzen2 lemonbar; do
        expected=$([[ $backend == plain ]] || echo "$backend")
        loaded=$(
            CFG_BACKEND=$backend
            com_backend_load || exit 1
            for name in dzen2:com_dzen2_draw_flags lemonbar:com_lemonbar_metric; do
                if declare -F "${name#*:}" >/dev/null; then echo "${name%%:*}"; fi
            done
        )
        assert_eq "$loaded" "$expected"
    done
}

test_dzen2_defaults_keep_config_values() (
    CFG_BACKEND=dzen2 CFG_HEIGHT=40
    CFG_DEFAULT_CENTERED_BARS_PARAMS=()
    com_backend_load
    assert_eq "${CFG_DEFAULT_STACK_BAR_PARAMS[*]}" '-bg <WIDGET_BG> -bottom_margin 2 -height 36'
    assert_eq "${#CFG_DEFAULT_CENTERED_BARS_PARAMS[@]}" 0
    assert_eq "${#CFG_DEFAULT_STACK_COLORS[@]}" 4
)

test_escape_markup() {
    local backend text
    local -A expected=([plain]='a^%{b' [dzen2]='a^^%{b' [lemonbar]='a^% {b')
    for backend in "${!expected[@]}"; do
        text=$(CFG_BACKEND=$backend; com_backend_load; text='a^%{b'; com_util_escape_markup text; printf %s "$text")
        assert_eq "$text" "${expected[$backend]}"
    done
}

# A timeout guards against the old endless `shift 2` loop.
test_draw_option_without_value() {
    local call message
    for call in \
        'com_dzen2_draw_stacked_bar res -width' \
        'com_dzen2_draw_h_stacked_bars res -values 1 -stacks' \
        'com_dzen2_draw_centered_bars res a a -height' \
        'com_dzen2_draw_flags res names states keys -label' \
        'com_util_cpu_get_adaptive_bar_params res -pcore_width'; do
        assert_fails timeout 5 "$TEST_BASH" -c 'source "$MODULE_CORE_DIR/functions"
            CFG_BACKEND=dzen2 CFG_HEIGHT=20; com_backend_load; '"$call" 2> "$TMP_DIR/error"
        file_text "$TMP_DIR/error"; message=$text
        assert_has "$message" "[ERROR] ${call%% *}(): Option ${call##* } needs a value"
    done
    CFG_BACKEND=dzen2 CFG_HEIGHT=20; com_backend_load
    com_dzen2_draw_stacked_bar res -values 50 -draw_outline
    assert_has "$res" '^ro(100x4)'
    assert_lacks "$res" '}'
}

# The branch for one stack of equal bars must give the bytes of the general
# code. The reference is the same function without that branch.
test_h_stacked_bars_single_stack() {
    CFG_BACKEND=dzen2 CFG_HEIGHT=20; com_backend_load
    local general branch='((_hs_stacks == 1))'
    general=$(declare -f com_dzen2_draw_h_stacked_bars)
    assert_has "$general" "$branch"
    general=${general/"$branch"/false}
    eval "general_bars ${general#com_dzen2_draw_h_stacked_bars }"

    local set count i values max expected actual
    local -a options
    RANDOM=7
    for ((set = 0; set < 150; set++)); do
        count=$((RANDOM % 20)) values=''
        max=$((RANDOM % 3 ? 28 : 1 + RANDOM % 1000))
        for ((i = 0; i < count; i++)); do
            values+="$((RANDOM % 4 ? RANDOM % (max + max / 5 + 1) : 0)),"
        done
        options=(-stacks 1 -values "${values%,}" -max_value "$max"
            -height $((RANDOM % 5 ? 5 + RANDOM % 40 : RANDOM % 4))
            -bar_width $((1 + RANDOM % 4)) -bar_padding $((RANDOM % 4))
            -bottom_margin $((RANDOM % 4)) -fg_colors 'red,<BAR3>'
            -bg "bg$((RANDOM % 2))" -border_fg "border$((RANDOM % 2))")
        ((RANDOM % 2)) || options+=(-text 'T %s' -text_fg fg -text_fn fn)
        general_bars expected "${options[@]}"
        com_dzen2_draw_h_stacked_bars actual "${options[@]}"
        assert_eq "$actual" "$expected"
    done
    # A sign in a number is normalized the same way.
    general_bars expected -values 100,100 -bar_padding +1 -bottom_margin +1
    com_dzen2_draw_h_stacked_bars actual -values 100,100 -bar_padding +1 -bottom_margin +1
    assert_eq "$actual" "$expected"
    # A negative padding can move backwards over empty bars.
    general_bars expected -values 20,0,20 -bar_width 1 -bar_padding -2
    com_dzen2_draw_h_stacked_bars actual -values 20,0,20 -bar_width 1 -bar_padding -2
    assert_eq "$actual" "$expected"
    local _hsb_out=''
    com_dzen2_draw_h_stacked_bars _hsb_out -values 100
    general_bars expected -values 100
    assert_eq "$_hsb_out" "$expected"
    # Empty samples, negative ones and the defaults.
    for values in '' ',,' '0,0,0' '-5,,100,0'; do
        general_bars expected -values "$values"
        com_dzen2_draw_h_stacked_bars actual -values "$values"
        assert_eq "$actual" "$expected"
    done
}

test_draw_flags_text_color() {
    CFG_BACKEND=dzen2 CFG_HEIGHT=20; com_backend_load
    local -A names=([a]=A [b]=B [c]=C [d]=D) states=([a]=ON [b]=ON [c]=OFF [d]=OFF)
    local -a keys=(a b c d)
    local plain red key
    com_dzen2_draw_flags plain names states keys -label L -label_highlight 0
    com_dzen2_draw_flags red names states keys -label L -color_fg red
    # Without -color_fg: background colour on filled flags, border colour on empty ones.
    for key in A B; do assert_has "$plain" "^fg(<WIDGET_FLAG_BG>)^p(-49;0)^ba(49,_CENTER)$key"; done
    assert_has "$plain" '^ro(50x9)^p(-49;0)^ba(49,_CENTER)C'
    assert_has "$plain" '^ro(50x8-0+8)^p(-49;0)^ba(49,_CENTER)D'
    assert_lacks "$plain" '}'
    for key in A B; do assert_has "$red" "^fg(red)^p(-49;0)^ba(49,_CENTER)$key"; done
    assert_has "$red" '^ro(50x9)^fg(red)^p(-49;0)^ba(49,_CENTER)C'
    assert_has "$red" '^ro(50x8-0+8)^fg(red)^p(-49;0)^ba(49,_CENTER)D'
}

test_draw_metrics_views_and_options() {
    CFG_BACKEND=dzen2 CFG_HEIGHT=20; com_backend_load
    local -A g_x_formatted=([a]=AAA [b]=BBB) g_x_alerts=()
    local -a c_visible_metrics_short=(a) c_visible_metrics_long=(a b)
    local g_x_short=1 out
    com_dzen2_draw_metrics out g_x g_x_short hide -label LBL
    assert_has "$out" LBL; assert_has "$out" AAA; assert_lacks "$out" BBB
    g_x_short=0
    com_dzen2_draw_metrics out g_x g_x_short hide -label LBL
    assert_has "$out" BBB
    # Config defaults override the module's label, module settings override both.
    local -a CFG_DEFAULT_DRAW_FLAG_PARAMS=(-label DEF)
    com_dzen2_draw_metrics out g_x g_x_short hide -label LBL
    assert_has "$out" DEF
    local -a c_additional_render_params=(-label OWN)
    com_dzen2_draw_metrics out g_x g_x_short hide -label LBL
    assert_has "$out" OWN; assert_lacks "$out" DEF
    c_visible_metrics_long=()
    com_dzen2_draw_metrics out g_x g_x_short hide
    assert_eq "$out" ''
    com_dzen2_draw_metrics out g_x g_x_short show
    assert_has "$out" OWN; assert_lacks "$out" AAA
}

test_cava_frame_text() {
    source "$MODULE_CORE_DIR/sc.functions"
    local c_height=7 result
    unset c_bar_chars
    shared_cava_frame_text result '0,1,2,3,4,5,6,7,8'
    assert_eq "$result" '▁▂▃▄▅▆▇██'
    shared_cava_frame_text result ',3,,bad,-1,2+3,7,'
    assert_eq "$result" '▁▄▁▁▁▁█▁'
    shared_cava_frame_text result '000,00003,18446744073709551616'
    assert_eq "$result" '▁▄█'

    c_height=28
    local -a c_bar_chars=()
    shared_cava_frame_text result '0,1,2,08,09,010,25,26,28,99'
    assert_eq "$result" '▁▁▂▃▃▄▇███'
    c_bar_chars=(. + '#')
    shared_cava_frame_text result '0,6,7,14,20,21,28,29'
    assert_eq "$result" '..+++###'

    for c_height in 0 -1 ''; do
        shared_cava_frame_text result '0,1'
        assert_eq "$result" '.#'
    done
    unset c_height
    shared_cava_frame_text result '0,1'
    assert_eq "$result" '.#'
}

test_msg_send_writes_one_line_to_the_panel() {
    source "$MODULE_CORE_DIR/functions"
    local longest status=0
    com_msg_send mem 1 || status=$?
    assert_eq "$status" 1; assert_absent "$TMP_DIR/in_panel"
    mkfifo "$TMP_DIR/in_panel"
    com_msg_send mem 1 # no reader: it must return at once
    open_fifo panel "$TMP_DIR/in_panel"
    com_msg_send mem popup; expect_line panel $'@mem popup\n'
    com_msg_send panel ' two  words '; expect_line panel $'@panel  two  words \n'
    repeat x 4090 longest # with "@mem " 4095 bytes
    com_msg_send mem "$longest"; expect_line panel "@mem $longest"$'\n'
    local -a bad=('mem' "mem ${longest}x" "mem ${longest:1}ї" 'a/b 1' 'a.b 1')
    local args
    for args in "${bad[@]}"; do
        status=0; com_msg_send ${args} || status=$?
        assert_eq "$status" 2
    done
    for args in '' $'two\nlines'; do
        status=0; com_msg_send mem "$args" || status=$?
        assert_eq "$status" 2
    done
    status=0; com_msg_send '' 1 || status=$?; assert_eq "$status" 2
    expect_quiet panel
}

test_msg_self_goes_to_the_module() {
    local FIFO_FILE=$TMP_DIR/out_my-mem status=0
    source "$MODULE_CORE_DIR/functions"
    mkfifo "$TMP_DIR/in_panel"
    open_fifo panel "$TMP_DIR/in_panel"
    com_msg_self 'view short'; expect_line panel $'@my-mem view short\n'
    com_msg_self || status=$?; assert_eq "$status" 2
    status=0; com_msg_self view short || status=$?; assert_eq "$status" 2
    FIFO_FILE='' source "$MODULE_CORE_DIR/functions" # not a module, a config
    status=0; com_msg_self view || status=$?; assert_eq "$status" 2
    expect_quiet panel
}

test_msg_send_starts_no_process() {
    command -v strace >/dev/null && strace -o /dev/null true 2>/dev/null || skip
    mkfifo "$TMP_DIR/in_panel"
    cat > "$TMP_DIR/send.bash" <<'SCRIPT'
source "$MODULE_CORE_DIR/functions"
: > "$TMP_DIR/begin"
com_msg_send mem 1 && com_msg_send panel compact && com_msg_self 1 || exit 1
: > "$TMP_DIR/end"
SCRIPT
    strace -f -e trace=process,pipe,pipe2,openat -o "$TMP_DIR/trace" env FIFO_FILE="$TMP_DIR/out_mem" "$TEST_BASH" "$TMP_DIR/send.bash"
    local line inside=0 found=''
    while IFS= read -r line; do
        case $line in
            *'/begin"'*) inside=1 ;;
            *'/end"'*) inside=2 ;;
            *clone*|*fork*|*execve*|*pipe*'('*) ((inside != 1)) || found+=$line ;;
        esac
    done < "$TMP_DIR/trace"
    assert_eq "$inside" 2; assert_eq "$found" ''
}

test_lifecycle_and_renderer_precedence() (
    MOD_NAME=MOD_TEST
    CFG_BACKEND=plain
    local suffix=caller prefix=caller func_name=caller
    local -a suffixes=(caller) prefixes=(caller) hook_order=()
    mod_init_vars() { hook_order+=(module_vars); }
    mod_init_plain_vars() { hook_order+=(backend_vars); }
    MOD_TEST_init_vars() { hook_order+=(config_vars); }
    MOD_TEST_init_plain_vars() { hook_order+=(config_backend_vars); }
    mod_init_draw() { hook_order+=(module_draw); }
    mod_init_plain_draw() { hook_order+=(backend_draw); }
    MOD_TEST_init_draw() { hook_order+=(config_draw); }
    MOD_TEST_init_plain_draw() { hook_order+=(config_backend_draw); }
    mod_draw_default() { printf '%s' fallback; }
    mod_draw_plain() { printf '%s' module; }
    MOD_TEST_draw() { printf '%s' config; }
    MOD_TEST_draw_plain() { printf '%s' config_backend; }
    mod_loop() {
        [[ ${hook_order[*]} == 'module_vars backend_vars config_vars config_backend_vars module_draw backend_draw config_draw config_backend_draw' ]] || exit 1
        [[ $suffix == caller && $prefix == caller && $func_name == caller &&
           ${suffixes[*]} == caller && ${prefixes[*]} == caller ]] || exit 1
        [[ $(com_module_draw) == "$expected" ]] || exit 1
        exit 0
    }
    local expected
    for expected in config_backend config module fallback; do
        (com_module_run) || exit 1
        case $expected in
            config_backend) unset -f MOD_TEST_draw_plain ;;
            config) unset -f MOD_TEST_draw ;;
            module) unset -f mod_draw_plain ;;
        esac
    done

    source "$MODULE_CORE_DIR/sc.functions"
    mod_draw_frame_plain() { :; }
    MOD_TEST_draw_frame_plain() { :; }
    MOD_TEST_draw_plain() { :; }
    MOD_TEST_draw_frame() { :; }
    MOD_TEST_draw() { :; }
    mod_draw_plain() { :; }
    mod_draw_frame() { :; }
    mod_draw_frame_default() { :; }
    for expected in MOD_TEST_draw_frame_plain MOD_TEST_draw_plain MOD_TEST_draw_frame MOD_TEST_draw mod_draw_frame_plain mod_draw_plain mod_draw_frame mod_draw_frame_default mod_draw_default; do
        shared_cava_select_renderer || exit 1
        [[ $_com_module_draw_fn == "$expected" ]] || exit 1
        case $expected in
            *_frame*) [[ $g_shared_cava_frame_mode == 1 ]] || exit 1 ;;
            *) [[ $g_shared_cava_frame_mode == 0 ]] || exit 1 ;;
        esac
        unset -f "$expected"
    done
    shared_cava_select_renderer
    assert_eq "$_com_module_draw_fn" shared_cava_draw_frame_text
    assert_eq "$g_shared_cava_frame_mode" 1
)


run_tests
