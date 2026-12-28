#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"
REPLACER=${REPLACER_BIN:-$TEST_ROOT/bin/nolifebar-replacer}
export REPLACER

replacement() {
    printf '%s\n' "$1" > "$TMP_DIR/rules"
    start_shell <<'SCRIPT'
exec "$REPLACER" "$TMP_DIR/rules"
SCRIPT
    input "$2"$'\n'; close_channel "$proc.in"
    expect_line "$proc.out" "$3"$'\n'; expect_exit 0
    drain "$proc.out"; assert_eq "$reply" ''
}
test_basic_replacement() { replacement 'apple: orange' apple orange; }
test_multiple_replacements() { replacement $'cat: dog\nbird: eagle' 'cat bird' 'dog eagle'; }
# First duplicate rule wins.
test_duplicate_replacement() { replacement $'hello: hi\nhello: hey' 'say hello to hello' 'say hi to hi'; }
test_no_replacement() { replacement 'foo: bar' hello hello; }
test_shift_replacement() { replacement '<long>: verylong' 'this is a <long> text' 'this is a verylong text'; }
test_blank_replacement() { replacement '' hello hello; }
test_multiple_nested_replacements() {
    replacement $'<cat> : dog\n# 1st\n<bird> : eagle\n# 2nd\n<predator> : <bird>\n# 3rd\n<creature> : <predator>' \
        'cat, <predator> <bird> <creature>' 'cat, eagle eagle eagle'
}
# The second line must not wait in a buffer until more input arrives.
test_lines_from_one_write_are_all_printed_at_once() {
    printf 'a: b\n' > "$TMP_DIR/rules"
    start_shell <<'SCRIPT'
exec "$REPLACER" "$TMP_DIR/rules"
SCRIPT
    input $'a1\na2\n\na3\npart'
    expect_line "$proc.out" $'b1\n'; expect_line "$proc.out" $'b2\n'
    expect_line "$proc.out" $'\n'; expect_line "$proc.out" $'b3\n'
    expect_quiet "$proc.out"
    input $'-a\ntail a'; expect_line "$proc.out" $'pbrt-b\n'
    close_channel "$proc.in"; expect_line "$proc.out" $'tbil b\n'; expect_exit 0
}
test_reload_replacements() {
    printf 'test: initial\n' > "$TMP_DIR/rules"
    start_shell <<'SCRIPT'
exec "$REPLACER" "$TMP_DIR/rules"
SCRIPT
    input $'test\n'; expect_line "$proc.out" $'initial\n'
    # One write, no truncation: shell > redirection used to generate a separate
    # truncate event and sometimes redraw twice. These rules have equal lengths.
    printf 'test: updated\n' | dd of="$TMP_DIR/rules" conv=notrunc status=none
    expect_line "$proc.out" $'updated\n'
    close_channel "$proc.in"; expect_exit 0
    drain "$proc.out"; assert_eq "$reply" ''
}

run_tests
