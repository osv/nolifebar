#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"
HELP=$TEST_ROOT/bin/nolifebar-help
TEST_SETUP=help_setup
help_setup() { unset MODULE_CORE_DIR CFG_BACKEND; }

# Modules of the checkout, without backups.
modules() {
    local file
    for file in "$CORE"/mod_*; do [[ ${file##*/} == *.* ]] || printf '%s\n' "${file##*/mod_}"; done
}
header_of() { awk 'NR > 1 { if (!/^#/) exit; print }' "$1"; }

test_every_setting_and_function_has_comment() { "$HELP" --check; }

test_check_reports_missing_comments() {
    local out
    cp -r "$CORE" "$TMP_DIR/core"
    sed -i 's/\(c_interval=2\) *#.*/\1/' "$TMP_DIR/core/mod_mem"
    sed -i '/^com_log_info TEXT/,+0d; /^# Write to the log/d; /^# com_log_info TEXT/d' "$TMP_DIR/core/functions"
    assert_fails env MODULE_CORE_DIR="$TMP_DIR/core" "$HELP" --check mem >"$TMP_DIR/out"
    file_text "$TMP_DIR/out"
    assert_has "$text" 'mem: no comment: c_interval'
    assert_fails env MODULE_CORE_DIR="$TMP_DIR/core" "$HELP" --check >"$TMP_DIR/out"
    file_text "$TMP_DIR/out"
    assert_has "$text" 'mem: no comment: c_interval'
    assert_has "$text" 'no comment: com_log_info'
}

test_check_rejects_unchecked_assignments() {
    local body
    cp -r "$CORE" "$TMP_DIR/core"
    for body in 'mod_init_vars() { c_one=1; }' \
                $'mod_init_vars() {\n\tc_one=1\n}' \
                $'mod_init_vars() {\n    c_two=2 c_one=1 # Two\n}' \
                $'mod_init_vars() {\n    ((1)) && c_one=1 # One\n}'; do
        printf '#!/usr/bin/env bash\n# Test.\n%s\n' "$body" > "$TMP_DIR/core/mod_bad"
        assert_fails env MODULE_CORE_DIR="$TMP_DIR/core" "$HELP" --check bad >"$TMP_DIR/out" 2>&1
        file_text "$TMP_DIR/out"
        [[ $text == *c_one* || $text == *'name() {'* ]] || fail "unclear: $text"
    done
    for body in $'function mod_init_vars() {\n    c_one=1 # One\n}' \
                $'mod_init_vars() {\n    #\n    c_one=1 #\n}'; do
        printf '#!/usr/bin/env bash\n# Test.\n%s\n' "$body" > "$TMP_DIR/core/mod_bad"
        assert_fails env MODULE_CORE_DIR="$TMP_DIR/core" "$HELP" --check bad
    done
}

# Code after an init function never reaches eval.
test_only_init_functions_are_run() {
    : > "$TMP_DIR/my.rc"
    local end
    for end in $'  }\ntouch RAN' '}; touch RAN' $'  }\ntouch RAN\nother() {\n    :\n}'; do
        printf '#!/usr/bin/env bash\n# Bad.\nmod_init_vars() {\n    c_one=1 # One\n%s\n' \
            "${end//RAN/$TMP_DIR/ran}" > "$TMP_DIR/mod_bad"
        assert_fails "$HELP" bad "$TMP_DIR/my.rc"
        assert_absent "$TMP_DIR/ran"
    done
}

test_check_reports_uncommented_override() {
    cp -r "$CORE" "$TMP_DIR/core"
    sed -i 's/\(c_show_empty=0\) *#.*/\1/' "$TMP_DIR/core/mod_xworkspaces"
    assert_fails env MODULE_CORE_DIR="$TMP_DIR/core" "$HELP" --check xworkspaces >"$TMP_DIR/out"
    file_text "$TMP_DIR/out"
    assert_has "$text" 'no comment: c_show_empty'
}

test_backend_name_may_have_underscores() {
    cp -r "$CORE" "$TMP_DIR/core"
    printf '%s\n' '#!/usr/bin/env bash' '# Test.' 'mod_init_plain_text_vars() {' '    c_one=1' '}' > "$TMP_DIR/core/mod_bad"
    assert_fails env MODULE_CORE_DIR="$TMP_DIR/core" "$HELP" --check bad >"$TMP_DIR/out"
    file_text "$TMP_DIR/out"
    assert_has "$text" 'no comment: c_one'
}

test_nothing_runs_without_config() {
    printf '%s\n' '#!/usr/bin/env bash' '# Other.' 'mod_init_vars() {' \
        "    touch '$TMP_DIR/ran'" '    c_interval=1 # Seconds' '}' "touch '$TMP_DIR/ran'" > "$TMP_DIR/mod_mem"
    cp -r "$CORE" "$TMP_DIR/core"
    cp "$TMP_DIR/mod_mem" "$TMP_DIR/core/"
    MODULE_CORE_DIR=$TMP_DIR/core "$HELP" mem >/dev/null
    MODULE_CORE_DIR=$TMP_DIR/core "$HELP" --check mem
    assert_absent "$TMP_DIR/ran"
}

test_config_may_use_any_name() {
    printf '%s\n' 'name=6 file=x shared=y' 'run() { :; }' 'header() { :; }' 'help_run() { :; }' \
        'MOD_MEM_init_vars() { c_interval=$name; unset c_popup_delay; }' > "$TMP_DIR/my.rc"
    local out
    out=$("$HELP" mem "$TMP_DIR/my.rc")
    assert_has "$out" 'c_interval="6"'
    assert_has "$out" 'unset c_popup_delay'
}

test_broken_config_is_an_error() {
    local body
    for body in 'MOD_MEM_init_vars() {' \
                'MOD_MEM_init_vars() { exit 3; }' 'source /no/such/file || return 3' \
                $'source /no/such/file\nMOD_MEM_init_vars() { c_interval=9; }'; do
        printf '%s\n' "$body" > "$TMP_DIR/my.rc"
        assert_fails "$HELP" mem "$TMP_DIR/my.rc"
    done
}

# A setting the code reads is a default or is named in the header.
test_used_settings_are_listed() {
    local module name out files
    for module in $(modules); do
        out=$("$HELP" "$module")
        files=("$CORE/mod_$module")
        [[ $module != cava_* ]] || files+=("$CORE/sc.functions")
        for name in $(sed 's/#.*//' "${files[@]}" | grep -ohE '\bc_[a-z0-9_]+' | sort -u); do
            # An option of the event loop, see "hooks"; a field of ZFS arcstats.
            [[ $name != c_source_control && $name != c_min ]] || continue
            grep -qE "^ *$name(=| )|[ ;]$name=|^ +$name  " <<< "$out" || fail "$module: $name is not described"
        done
    done
}

# Names and keys of the recorded module data are in the Data section.
test_data_section_names_recorded_data() {
    local file module data
    for file in "$TEST_ROOT"/test/visual/data/*/*.bash; do
        module=${file##*/}; module=${module%%.*}
        data=$(header_of "$CORE/mod_$module" | sed -n '/^# Data/,/^# \(Arguments\|Clicks\)/{/^# Data/!p}')
        (
            sample_vars=()
            source "$file"
            for name in "${sample_vars[@]}"; do
                grep -qwF -- "$name" <<< "$data" || fail "$module: $name is not in Data" || exit 1
                declare -n array=$name
                if [[ ${array@a} == *A* ]]; then
                    for key in "${!array[@]}"; do
                        grep -qwF -- "$key" <<< "$data" || fail "$module: key $key is not in Data" || exit 1
                    done
                fi
                unset -n array
            done
        )
    done
}

test_header_state_exists_in_code() {
    local module name file files
    for module in $(modules); do
        files=("$CORE/mod_$module")
        [[ $module != cava_* ]] || files+=("$CORE/sc.functions")
        for name in $(for file in "${files[@]}"; do header_of "$file"; done | grep -ohE '\bg_[a-z0-9_]+' | sort -u); do
            [[ $name != *_ ]] || continue # g_shared_cava_*
            # A prefix such as g_network_metric names the _values, _alerts arrays.
            sed 's/^[ \t]*#.*//' "${files[@]}" | grep -qw -- "$name" || fail "$module: $name is not in the code"
        done
    done
}

test_module_help() {
    local out
    out=$("$HELP" disk_io)
    assert_has "$out" 'g_disk_io_metric_values'
    assert_has "$out" 'Renderers: mod_draw_default mod_draw_dzen2 mod_draw_lemonbar'
    assert_has "$out" '# Seconds between samples'
    out=$("$HELP" cava_out)
    assert_has "$out" 'g_shared_cava_sample'
    assert_has "$out" 'c_padding=1'
    out=$("$HELP" cava_in)
    # The module replaces the shared lemonbar settings.
    assert_has "$out" 'c_bars=6'
    assert_lacks "$out" 'c_bars=12'
}

# Works without nvidia-smi; only changed settings are listed.
test_config_changes() {
    local out changed name
    mkdir "$TMP_DIR/fake"
    for name in nvidia-smi pactl; do
        printf '#!/bin/sh\ntouch "%s"\nexit 1\n' "$TMP_DIR/ran" > "$TMP_DIR/fake/$name"
        chmod +x "$TMP_DIR/fake/$name"
    done
    out=$(PATH=$TMP_DIR/fake:$PATH "$HELP" nvidia "$CORE/cfg-top-bar.rc")
    assert_absent "$TMP_DIR/ran"
    changed=${out#*changed by }
    assert_has "$changed" 'c_interval="6"'
    assert_lacks "$changed" 'c_gpu_index'
    out=$("$HELP" network "$CORE/cfg-top-bar.rc")
    assert_has "${out#*changed by }" 'c_rx_min_log_scale="2"'
    printf '%s\n' 'MOD_CLOCK_init_vars() { c_format=new; }' 'MOD_CLOCK_draw() { :; }' > "$TMP_DIR/my.rc"
    printf '%s\n' '#!/usr/bin/env bash' '# My clock.' 'mod_init_vars() {' \
        '    c_format=old # Format' '}' > "$TMP_DIR/mod_clock"
    out=$("$HELP" clock "$TMP_DIR/my.rc")
    assert_has "$out" 'My clock.'
    assert_has "$out" 'c_format="new"'
    assert_has "$out" 'Renderers of the config: MOD_CLOCK_draw'
}

test_every_shipped_module_with_shipped_configs() {
    local module config out backend
    for module in $(modules); do
        for config in cfg-top-bar.rc cfg-lemonbar.rc; do
            out=$("$HELP" "$module" "$CORE/$config")
            backend=dzen2
            [[ $config != *lemonbar* ]] || backend=lemonbar
            assert_has "$out" "(backend $backend)"
        done
    done
}

test_launcher_variables() {
    printf '%s\n' 'MOD_MEM_init_vars() { c_path=$TMP_DIR/data:$FIFO_FILE; }' > "$TMP_DIR/my.rc"
    local out
    out=$(FIFO_FILE=/other "$HELP" mem "$TMP_DIR/my.rc")
    assert_has "$out" 'c_path="/tmp/nolifebar--my.rc/data:/tmp/nolifebar--my.rc/out_mem"'
}

test_missing_command_is_a_warning() {
    printf '%s\n' 'if no_such_command 2>/dev/null; then :; fi' \
        'MOD_MEM_init_vars() { if missing_optional 2>/dev/null; then c_interval=5; else c_interval=9; fi; }' \
        > "$TMP_DIR/my.rc"
    local out
    out=$("$HELP" mem "$TMP_DIR/my.rc")
    assert_has "$out" 'c_interval="9"'
    printf '%s\n' 'MOD_MEM_init_vars() { no_such_command; c_interval=1; }' > "$TMP_DIR/my.rc"
    out=$("$HELP" mem "$TMP_DIR/my.rc" 2>&1)
    assert_has "$out" 'no_such_command: not found, the settings below may be incomplete'
    assert_has "$out" 'c_interval="1"'
}

# PATH has the programs beside the command, as in the launcher.
test_launcher_path() {
    ln -s "$HELP" "$TMP_DIR/link"
    printf '%s\n' 'MOD_MEM_init_vars() { c_path=$(command -v nolifebar-start); }' > "$TMP_DIR/my.rc"
    local out
    out=$("$TMP_DIR/link" mem "$TMP_DIR/my.rc")
    assert_has "$out" "c_path=\"$TEST_ROOT/bin/nolifebar-start\""
}

test_function_list() {
    local out
    out=$("$HELP" com_)
    assert_has "$out" 'com_snapshot_read: Fill the arrays from a record of com_snapshot_emit'
    assert_has "$out" 'com_util_get_uptime: VAR = time since boot in hundredths of a second (FILE: /proc/uptime)'
    assert_has "$out" 'com_log_info: Write to the log (stderr)'
    assert_has "$out" 'com_dzen2_draw_flags: Draw ON/OFF flags in two rows'
    assert_lacks "$out" $':\n'
}

test_own_module_by_path() {
    printf '%s\n' '#!/usr/bin/env bash' '# A clock.' 'mod_init_vars() {' '    c_format=x # Format' '    c_zone=y' '}' > "$TMP_DIR/mod_clock"
    cd "$TMP_DIR"
    assert_fails "$HELP" --check ./mod_clock > out
    assert_file out $'./mod_clock: no comment: c_zone\n'
    printf 'MOD_CLOCK_init_vars() { c_format=z; }\n' > bar.rc
    local text; text=$("$HELP" ./mod_clock bar.rc)
    assert_has "$text" 'A clock.'; assert_has "$text" MOD_CLOCK_init_vars; assert_has "$text" 'c_format="z"'
}

# --check reads only these forms of definitions.
test_shipped_definitions_are_plain() {
    assert_fails grep -nE '^[[:space:]]*function[[:space:]]|^[[:space:]]+(com_|mod_init)[a-z0-9_]*[[:space:]]*\(\)|^(com_|mod_init)[a-z0-9_]*[[:space:]]+\(' \
        "$CORE"/{module,functions,events,popup,*.functions} $(for m in $(modules); do echo "$CORE/mod_$m"; done)
}

test_click_descriptions_name_messages() {
    local file name out
    for file in "$CORE"/mod_*; do
        name=${file##*/mod_}
        [[ $name != *.* ]] || continue
        out=$("$HELP" "$name")
        assert_lacks "$out" USR1
        assert_lacks "$(sed -n '/^Clicks:/,/^$/p' <<< "$out")" USR
    done
}

test_function_and_hooks_help() {
    local out
    out=$("$HELP" com_snapshot_emit)
    assert_has "$out" 'com_snapshot_emit ARRAY...'
    out=$("$HELP" com_dzen2_popup)
    assert_has "$out" '-on_left_click'
    out=$("$HELP" hooks)
    assert_has "$out" 'mod_on_data'
    assert_fails "$HELP" com_no_such_function
    assert_fails "$HELP" no_such_module
    assert_fails "$HELP" disk_io "$TMP_DIR/no.rc"
}

# The layout of make install, started through a symlink.
test_installed_and_symlinked() {
    mkdir -p "$TMP_DIR/prefix/bin" "$TMP_DIR/prefix/lib" "$TMP_DIR/links"
    cp "$HELP" "$TMP_DIR/prefix/bin/"
    cp -r "$CORE" "$TMP_DIR/prefix/lib/nolifebar"
    ln -s "$TMP_DIR/prefix/bin/nolifebar-help" "$TMP_DIR/links/nolifebar-help"
    local out
    out=$(cd / && "$TMP_DIR/links/nolifebar-help" mem)
    assert_has "$out" 'g_mem_stats'
}

run_tests
