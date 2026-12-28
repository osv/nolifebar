# Sourced by run.bash for lemonbar-clicks, on its private display.
start_click_panel() {
    local tool
    local -x VISUAL_MODULES='xworkspaces xkbd pulse cava_out' CLICK_DIR=$work
    need xdotool magick
    real_xdotool=$(realpath "$(type -P xdotool)") || die 'cannot locate xdotool'
    mkdir "$work/actions" || die 'cannot create click stubs'
    for tool in xkb-switch xdotool pactl; do
        cat > "$work/actions/$tool" <<'STUB'
#!/bin/sh
printf '%s %s\n' "${0##*/}" "$*" >> "$CLICK_DIR/events"
STUB
        chmod +x "$work/actions/$tool" || die "cannot install $tool stub"
    done
    printf 'source %q\n' "$VISUAL_CONFIG" > "$work/clicks.rc" || die 'cannot write click config'
    cat >> "$work/clicks.rc" <<'CONFIG'
# The installed launcher prefixes PATH with real programs before loading us.
export PATH="$CLICK_DIR/actions:$PATH"

# Run after panel.rc's replay hook. Its usual sleep would die on SIGUSR2.
# Observe the actual control byte from the worker via the broker.
MOD_CAVA_OUT_init_lemonbar_draw() {
    mod_collect() {
        local sample_line control
        trap '' USR2
        source "$visual_file"
        printf '%s\n' "$sample_line"
        IFS= read -r -t 45 -N 1 -u "$_com_event_wait_fd" control || return 1
        printf 'cava_out %s\n' "$control" >> "$CLICK_DIR/events"
        exec sleep 45
    }
}

click_bar=( "${CFG_STATUS_BAR_CMD[@]}" )
CFG_STATUS_BAR_CMD=(click_panel)
click_panel() {
    # Mark the recorded labels with distinct backgrounds, leaving actions and
    # text widths intact. Only the four sampled modules can produce frames.
    sed -u -E 's/1:DEV/%{B#fb0001}&%{B-}/; s/Eng/%{B#fb0002}&%{B-}/;
               s/vol /%{B#fb0003}&%{B-}/; s/[▁▂▃▄▅▆▇█]+/%{B#fb0004}&%{B-}/' |
    {
        local line
        while IFS= read -r -t 15 line; do
            [[ $line == *'#fb0001'* && $line == *'#fb0002'* &&
               $line == *'#fb0003'* && $line == *'#fb0004'* ]] || continue
            # Both lines must arrive in one write, with nothing after them until
            # a click: buffered stdin then leaves "first" on the screen. Bash's
            # printf writes each line on its own, cat sends the file at once.
            printf 'first\n%s\n' "$line" > "$CLICK_DIR/burst"
            cat "$CLICK_DIR/burst" -
            break
        done
    } | "${click_bar[@]}"
}
CONFIG
    local -x VISUAL_CONFIG=$work/clicks.rc
    start_panel lemonbar-clicks
}

# Trim to the marker's bounding box in the screenshot and click its centre.
# A black border keeps the trim background unambiguous even at the screen edge.
click_position() {
    local point
    point=$(magick "$work/actual.png" -fill black +opaque "$1" \
        -bordercolor black -border 1 -trim \
        -format '%[fx:int(page.x+w/2)-1] %[fx:int(page.y+h/2)-1]' info:) || return 1
    [[ $point =~ ^[0-9]+\ [0-9]+$ ]] || return 1
    read -r x y <<< "$point"
}

expect_click() {
    local x y deadline
    click_position "$1" || { echo "Missing block for $3"; return 1; }
    : > "$work/events"
    timeout 3 "$real_xdotool" mousemove "$x" "$y" click "$2" || return 1
    deadline=$((SECONDS + 5))
    while ((SECONDS < deadline)); do
        [[ $(<"$work/events") != "$3" ]] || return 0
        sleep .05
    done
    echo "Expected '$3' at $x,$y, got '$(<"$work/events")'"
    return 1
}

check_clicks() {
    local x y deadline=$((SECONDS + 15))
    until shot "$work/actual.png" && click_position '#fb0001' 2>/dev/null; do
        ((SECONDS < deadline)) || { echo 'Missing second frame of lemonbar burst'; return 1; }
        sleep .1
    done
    expect_click '#fb0002' 1 'xkb-switch -n' || return 1
    expect_click '#fb0001' 1 'xdotool set_desktop 0' || return 1
    expect_click '#fb0003' 4 'pactl set-sink-volume test-sink +5%' || return 1
    cp "$work/actual.png" "$work/playing.png" || return 1
    expect_click '#fb0004' 1 'cava_out 1' || return 1
    wait_match "$work/playing.png" || { echo 'CAVA picture changed on pause'; return 1; }
}
