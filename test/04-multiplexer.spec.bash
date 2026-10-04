#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"

mux_setup() {
    local name
    for name in template out_a out_b; do
        mkfifo "$TMP_DIR/$name"; open_fifo "$name" "$TMP_DIR/$name"
    done
    start_shell <<'SCRIPT'
exec "$MULTIPLEXER" "$TMP_DIR/template" "$TMP_DIR/out_a" "$TMP_DIR/out_b"
SCRIPT
    send template $'[{out_a}|{out_b}]\n'
    expect_mux $'[|]\n'
}
TEST_SETUP=mux_setup
expect_mux() {
    local expected=$1 deadline=$(( ${EPOCHREALTIME/./} + 3000000 ))
    while :; do
        read_line "$proc.out"
        [[ $line == "$expected" ]] && break
        (( ${EPOCHREALTIME/./} < deadline )) || { fail 'missing multiplexer frame'; return 1; }
    done
}

test_partial_lines_are_not_published() {
    send out_a hel; expect_quiet "$proc.out"
    send out_b $'B\n'; expect_mux $'[|B]\n'
    send out_a $'lo\n'; expect_mux $'[hello|B]\n'
}
test_clear_and_multiple_records() {
    send out_a $'old\n'; expect_mux $'[old|]\n'
    send out_a $'one\ntwo\n'; expect_mux $'[two|]\n'
    send out_a $'\n'; expect_mux $'[|]\n'
}
test_writer_closes_between_updates_without_restarting_module() {
    send out_a $'first\n'; expect_mux $'[first|]\n'
    close_channel out_a; expect_quiet "$proc.out"
    open_fifo out_a "$TMP_DIR/out_a"
    send out_a $'second\n'; expect_mux $'[second|]\n'
    expect_quiet "$proc.out"
}
test_large_fragmented_line_and_overflow_recovery() {
    local x y z
    repeat x 20000 x; repeat y 20000 y; repeat z 70000 z
    send out_a "$x"; expect_quiet "$proc.out"
    send out_a "$y"$'\n'; expect_mux "[$x$y|]"$'\n'
    send out_a "$z"$'\nrecovered\n'; expect_mux $'[recovered|]\n'
    drain "$proc.err"; assert_has "$reply" 'oversized line discarded'
}
test_composed_output_and_placeholder_bounds() {
    local x placeholder
    repeat x 40000 x; repeat x 300 placeholder
    send out_a "$x"$'\n'; expect_mux "[$x|]"$'\n'
    send template $'{out_a}{out_a}\n'; expect_quiet "$proc.out"
    send template "{$placeholder}"$'\n'; expect_quiet "$proc.out"
    send template $'{unterminated\n'; expect_quiet "$proc.out"
    send template $'ok\n'; expect_mux $'ok\n'
    alive
}
test_regular_files_initialize_and_update() {
    printf '<{file-value}>\n' > "$TMP_DIR/file-template"
    printf 'initial\n' > "$TMP_DIR/file-value"
    start_shell <<'SCRIPT'
exec "$MULTIPLEXER" "$TMP_DIR/file-template" "$TMP_DIR/file-value"
SCRIPT
    expect_line "$proc.out" $'<initial>\n'
    printf 'updated\n' > "$TMP_DIR/file-value"
    expect_mux $'<updated>\n'
}

run_tests
