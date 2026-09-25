#!/usr/bin/env bash

MODULE_CORE_DIR="./lib/nolifebar/"
. "./lib/nolifebar/functions"

# ANSI color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m' # No Color

# Variables to track test results
all_tests_passed=true
test_count=0
failed_tests=0

# Function to mark a test as failed
mark_test_failed() {
    all_tests_passed=false
    ((failed_tests++))
}

# Function to increment the test count
increment_test_count() {
    ((test_count++))
}

# Test function
test_apply_dictionary_value_format() {
    increment_test_count

    # Declare target, source and format dictionaries
    declare -A target_kv=()
    declare -A source_kv=(
        ["apple"]="5"
        ["carrot"]="2"
        ["banana"]="7"
    )

    declare -A format_kv=(
        ["apple"]="Number of apples: %d"
        ["carrot"]="Number of carrots: %d"
    )

    # Apply the formatting
    com_util_apply_dictionary_value_format target_kv source_kv format_kv

    # Expected output
    local expected_apple="Number of apples: 5"
    local expected_carrot="Number of carrots: 2"
    local expected_banana="7"

    # Assertions
    if [[ "${target_kv["apple"]}" == "$expected_apple" ]] && \
       [[ "${target_kv["carrot"]}" == "$expected_carrot" ]] && \
       [[ "${target_kv["banana"]}" == "$expected_banana" ]]; then
        echo -e "${FUNCNAME[0]} - ${GREEN}Test passed.${NC}"
    else
        echo -e "${FUNCNAME[0]} - ${RED}Test failed.${NC}"
        echo "Expected: apple=\"$expected_apple\", carrot=\"$expected_carrot\", banana=\"$expected_banana\""
        echo "Got: apple=\"${target_kv["apple"]}\", carrot=\"${target_kv["carrot"]}\", banana=\"${target_kv["banana"]}\""
        mark_test_failed
    fi
}

test_update_threshold() {
    increment_test_count

    # Declare the result, data, and threshold dictionaries
    declare -A result_kv=()
    declare -A data_kv=(
        ["sensor1"]="51"
        ["sensor2"]="49"
        ["sensor3"]="anc"
        ["sensor4"]="10"
    )
    declare -A threshold_kv=(
        ["sensor1"]="50"
        ["sensor2"]="50"
        ["sensor3"]="75"
    )

    # Apply the com_util_update_threshold function
    com_util_update_threshold result_kv data_kv threshold_kv

    # Expected output
    local expected_sensor1="ON"
    local expected_sensor2="OFF"
    local expected_sensor3="OFF"

    # Assertions
    if [[ "${result_kv["sensor1"]}" == "$expected_sensor1" ]] && \
        [[ "${result_kv["sensor2"]}" == "$expected_sensor2" ]] && \
        [[ "${result_kv["sensor3"]}" == "$expected_sensor3" ]]; then
        echo -e "${FUNCNAME[0]} - ${GREEN}Test passed.${NC}"
    else
        echo -e "${FUNCNAME[0]} - ${RED}Test failed.${NC}"
        echo "Expected: sensor1=\"$expected_sensor1\", sensor2=\"$expected_sensor2\", sensor3=\"$expected_sensor3\""
        echo "Got: sensor1=\"${result_kv["sensor1"]}\", sensor2=\"${result_kv["sensor2"]}\", sensor3=\"${result_kv["sensor3"]}\""
        mark_test_failed
    fi
}

# Test function for com_util_is_array
test_is_array() {
    increment_test_count

    local -a array_var=(1 2 3)
    local string_var="not an array"

    if com_util_is_array "array_var"; then
        echo -e "com_util_is_array (array): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_is_array (array): ${RED}Failed${NC}"
        mark_test_failed
    fi

    increment_test_count

    if ! com_util_is_array "string_var"; then
        echo -e "com_util_is_array (string): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_is_array (string): ${RED}Failed${NC}"
        mark_test_failed
    fi
}

# Test function for com_util_is_array_not_empty
test_is_array_not_empty() {
    increment_test_count

    local -a non_empty_array=(1 2 3)
    local -a empty_array=()
    local string_var="not an array"

    # Test with a non-empty array
    if com_util_is_array_not_empty "non_empty_array"; then
        echo -e "com_util_is_array_not_empty (non-empty array): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_is_array_not_empty (non-empty array): ${RED}Failed${NC}"
        mark_test_failed
    fi

    increment_test_count

    # Test with an empty array
    if ! com_util_is_array_not_empty "empty_array"; then
        echo -e "com_util_is_array_not_empty (empty array): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_is_array_not_empty (empty array): ${RED}Failed${NC}"
        mark_test_failed
    fi

    increment_test_count

    # Test with a non-array variable
    if com_util_is_array_not_empty "string_var"; then
        echo -e "com_util_is_array_not_empty (string): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_is_array_not_empty (string): ${RED}Failed${NC}"
        mark_test_failed
    fi
}

# Test function for com_util_create_log_scale
test_create_log_scale() {
    increment_test_count

    local -a scale_points
    com_util_create_log_scale scale_points 10 1000 5

    local expected_scale=(10 32 100 316 1000)
    if [[ "${scale_points[*]}" == "${expected_scale[*]}" ]]; then
        echo -e "com_util_create_log_scale: ${GREEN}Passed${NC}"
    else
        echo -e "com_util_create_log_scale: ${RED}Failed${NC}"
        echo "Expected: ${expected_scale[*]}"
        echo "Got: ${scale_points[*]}"
        mark_test_failed
    fi
}

# Test function for com_util_find_scale_point
test_find_scale_point() {
    increment_test_count

    local -a scale_points=(1 10 100 1000)
    local result

    com_util_find_scale_point result scale_points 15
    if [[ "$result" -eq 2 ]]; then
        echo -e "com_util_find_scale_point (15): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_find_scale_point (15): ${RED}Failed${NC}"
        echo "Expected: 2, Got: $result"
        mark_test_failed
    fi

    increment_test_count

    com_util_find_scale_point result scale_points 100
    if [[ "$result" -eq 3 ]]; then
        echo -e "com_util_find_scale_point (100): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_find_scale_point (100): ${RED}Failed${NC}"
        echo "Expected: 3, Got: $result"
        mark_test_failed
    fi

    increment_test_count

    com_util_find_scale_point result scale_points 1000
    if [[ "$result" -eq 4 ]]; then
        echo -e "com_util_find_scale_point (1000): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_find_scale_point (1000): ${RED}Failed${NC}"
        echo "Expected: 3, Got: $result"
        mark_test_failed
    fi

    com_util_find_scale_point result scale_points 1001
    if [[ "$result" -eq 4 ]]; then
        echo -e "com_util_find_scale_point (1000): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_find_scale_point (1000): ${RED}Failed${NC}"
        echo "Expected: 3, Got: $result"
        mark_test_failed
    fi
}

# Test function for com_util_ceil_division
test_ceil_division() {
    increment_test_count

    local result

    com_util_ceil_division result 5 2
    if [[ "$result" -eq 3 ]]; then
        echo -e "com_util_ceil_division (5 / 2): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_ceil_division (5 / 2): ${RED}Failed${NC}"
        echo "Expected: 3, Got: $result"
        mark_test_failed
    fi

    increment_test_count

    com_util_ceil_division result 4 2
    if [[ "$result" -eq 2 ]]; then
        echo -e "com_util_ceil_division (4 / 2): ${GREEN}Passed${NC}"
    else
        echo -e "com_util_ceil_division (4 / 2): ${RED}Failed${NC}"
        echo "Expected: 2, Got: $result"
        mark_test_failed
    fi
}

# Test function for com_util_bytes_to_gigabytes_rounded
test_bytes_to_gigabytes_rounded() {
    increment_test_count

    local result

    # Test 1: Standard input
    com_util_bytes_to_gigabytes_rounded result 1234567890
    if [[ "$result" == "1.1" ]]; then
        echo -e "com_util_bytes_to_gigabytes_rounded (1234567890) == 1.1: ${GREEN}Passed${NC}"
    else
        echo -e "com_util_bytes_to_gigabytes_rounded (1234567890): ${RED}Failed${NC}"
        echo "Expected: 1.1, Got: $result"
        mark_test_failed
    fi

    increment_test_count

    # Test 2: Exact 1 GB
    com_util_bytes_to_gigabytes_rounded result $((1024 * 1024 * 1024))
    if [[ "$result" == "1.0" ]]; then
        echo -e "com_util_bytes_to_gigabytes_rounded (1024^3) == 1.0: ${GREEN}Passed${NC}"
    else
        echo -e "com_util_bytes_to_gigabytes_rounded (1024^3): ${RED}Failed${NC}"
        echo "Expected: 1.0, Got: $result"
        mark_test_failed
    fi

    increment_test_count

    # Test 3: Less than 1 GB
    com_util_bytes_to_gigabytes_rounded result $((512 * 1024 * 1024))
    if [[ "$result" == "0.5" ]]; then
        echo -e "com_util_bytes_to_gigabytes_rounded (512MB) == 0.5: ${GREEN}Passed${NC}"
    else
        echo -e "com_util_bytes_to_gigabytes_rounded (512MB): ${RED}Failed${NC}"
        echo "Expected: 0.5, Got: $result"
        mark_test_failed
    fi

    increment_test_count

    # Test 4: Rounding test
    com_util_bytes_to_gigabytes_rounded result 1610612736  # ~1.5 GB
    if [[ "$result" == "1.5" ]]; then
        echo -e "com_util_bytes_to_gigabytes_rounded (1610612736) == 1.5: ${GREEN}Passed${NC}"
    else
        echo -e "com_util_bytes_to_gigabytes_rounded (1610612736): ${RED}Failed${NC}"
        echo "Expected: 1.5, Got: $result"
        mark_test_failed
    fi

    com_util_bytes_to_gigabytes_rounded result 0
    if [[ "$result" == "0" ]]; then
        echo -e "com_util_bytes_to_gigabytes_rounded (0) == 0: ${GREEN}Passed${NC}"
    else
        echo -e "com_util_bytes_to_gigabytes_rounded (0): ${RED}Failed${NC}"
        echo "Expected: 0, Got: $result"
        mark_test_failed
    fi
}

# A breaking rename: the libraries expose only the new API, with no aliases.
test_public_api() (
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
        mod_snapshot_field:_com_snapshot_field
        mod_stop_tree:_com_event_stop_tree
        mod_collector_cleanup:_com_event_collector_cleanup
        mod_event_read_bytes:_com_event_read_bytes
        mod_event_dispatch:_com_event_dispatch
        handle_sigusr2:shared_cava_handle_sigusr2
        generate_color_variables:com_util_generate_color_variables
        check_dependencies:com_util_check_dependencies
        mod_request_redraw:com_legacy_request_redraw
        mod_publish:com_legacy_publish
        mod_wait:com_legacy_wait
        mod_read_line:com_legacy_read_line
        read_sleep:com_legacy_read_sleep
        sleep_forever:com_legacy_sleep_forever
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

# Use caller names that used to collide with helper locals and loop indices.
test_helper_scope() (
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
)

# Run the tests
increment_test_count
test_lifecycle_and_renderer_precedence || mark_test_failed
increment_test_count
test_public_api || mark_test_failed
increment_test_count
test_helper_scope || mark_test_failed
test_apply_dictionary_value_format
test_update_threshold
test_is_array
test_is_array_not_empty
test_create_log_scale
test_find_scale_point
test_ceil_division
test_bytes_to_gigabytes_rounded

# Print summary and exit with code 1 if any test failed
echo
if [ "$all_tests_passed" = false ]; then
    echo -e "${RED}One or more tests failed.${NC}"
    echo -e "${RED}Failed: $failed_tests/${test_count} tests.${NC}"
    exit 1
else
    echo -e "${GREEN}All tests passed.${NC}"
    echo -e "${GREEN}Passed: $test_count/$test_count tests.${NC}"
    exit 0
fi
