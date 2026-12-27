#!/usr/bin/env bash
# Live test of mod_xmonad: real xmonad (from the shipped example), dzen2, xprop
# and xmonadctl on a private Xvfb display, driven by real mouse/keyboard events.
# Usage: e2e.bash [output-dir]    Exit status 0 = every check passed.
# Env: XMONAD_GHC=/path/to/ghc    compiler that can see xmonad-contrib
set -u
ROOT=$(cd -- "${BASH_SOURCE[0]%/*}/../../../.." && pwd)
if [[ -n ${1:-} ]]; then mkdir -p "$1"; OUT=$(realpath "$1"); else OUT=$(mktemp -d /tmp/xmonad-e2e.XXXXXX); fi
PFX=$OUT/inst; XHOME=$OUT/home; CACHE=$XHOME/cache; XM=$CACHE/xmonad-$(uname -m)-linux
ICON_X=10 ICON_Y=15 failed=0 shots=0
declare -A PID=()

die() { printf 'ABORT: %s (logs: %s)\n' "$*" "$OUT" >&2; exit 2; }
ok() { printf 'OK    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; failed=$((failed + 1)); }
# Only processes started here are ever signalled.
stop() { [[ -z ${PID[$1]:-} ]] || { kill "${PID[$1]}" 2>/dev/null; wait "${PID[$1]}" 2>/dev/null; unset "PID[$1]"; }; }
cleanup() { local p; for p in cat bar xterm1 xterm2 xmonad xvfb; do stop "$p"; done; }
trap cleanup EXIT
trap 'exit 130' INT TERM

for tool in Xvfb xprop xdotool xmonadctl xterm dzen2 make; do
    type "$tool" &>/dev/null || die "missing executable: $tool"
done
find_ghc() {
    local ghc
    for ghc in "${XMONAD_GHC:-}" "$(type -P ghc)" /nix/store/*-ghc-*-with-packages/bin/ghc; do
        [[ -x $ghc ]] && "${ghc%/*}/ghc-pkg" list 2>/dev/null | grep -q xmonad-contrib && { printf '%s' "$ghc"; return; }
    done
    return 1
}
GHC=$(find_ghc) || die 'no ghc with xmonad-contrib; set XMONAD_GHC'

echo "== build and install to $PFX"
{ make -C "$ROOT" && make -C "$ROOT" install prefix="$PFX"; } > "$OUT/build.log" 2>&1 || die 'make install failed, see build.log'
mkdir -p "$CACHE" "$XHOME/config" "$XHOME/data" "$OUT/hs"
cp "$PFX/share/nolifebar/examples/xmonad.hs" "$OUT/hs/" || die 'example is not installed'
(cd "$OUT/hs" && "$GHC" -threaded -o "$XM" xmonad.hs) > "$OUT/ghc.log" 2>&1 || die 'example does not compile, see ghc.log'
ok 'example compiles'

# -dock matters: without it xmonad puts windows over the bar and clicks miss it.
cat > "$OUT/bar.rc" <<'RC'
CFG_MODULES=("xmonad")
CFG_REPLACE_TXT="$THEME_CATPPUCCIN_MACCHIATO"
CFG_HEIGHT=30
CFG_STATUS_BAR_CMD=(dzen2 -dock -ta l -h 30 -w 800)
MAIN_format_template() { printf '{out_xmonad} | end\n'; }
RC

# -noreset keeps atoms and properties when the last client disconnects.
Xvfb -displayfd 9 -noreset -screen 0 800x300x24 9>"$OUT/display" 2>"$OUT/xvfb.log" & PID[xvfb]=$!
for _ in {1..50}; do [[ -s $OUT/display ]] && break; sleep .1; done
[[ -s $OUT/display ]] || die 'Xvfb did not start'
DISPLAY=:$(<"$OUT/display"); export DISPLAY
echo "== display $DISPLAY"

setp() { xprop -root -f "_XMONAD_LOG_$1" 8u -set "_XMONAD_LOG_$1" "$2"; }
state() { LC_ALL=C xprop -root -notype _XMONAD_LOG_{LAYOUT,POSITION,HIDDEN,FLOAT,KEY_PREFIX} | sed -E 's/^_XMONAD_LOG_[A-Z_]+(:.*| = )//; s/"//g' | paste -sd'|'; }
# expect NAME 'layout|position|hidden|float|key_prefix'
expect() {
    local actual i
    for i in {1..30}; do actual=$(state); [[ $actual == "$2" ]] && { ok "$1: $actual"; return; }; sleep .1; done
    bad "$1: expected '$2', got '$actual'"
}
shot() { shots=$((shots + 1)); sleep .3; import -window root -crop 800x60+0+0 +repage "$OUT/shot$shots-$1.png" 2>/dev/null || :; }

echo '== bar first, xmonad second: properties do not exist yet'
"$PFX/bin/nolifebar-start" "$OUT/bar.rc" > "$OUT/bar.log" 2>&1 & PID[bar]=$!
sleep 1.5
env HOME="$XHOME" XMONAD_CONFIG_DIR="$XHOME/config" XMONAD_CACHE_DIR="$CACHE" XMONAD_DATA_DIR="$XHOME/data" \
    "$XM" > "$OUT/xmonad.log" 2>&1 & PID[xmonad]=$!
expect 'empty workspace' 'tall||||'
xterm -e cat 2>/dev/null & PID[xterm1]=$!
expect 'one window' 'tall|1/1|||'
xterm -e cat 2>/dev/null & PID[xterm2]=$!
expect 'two windows' 'tall|1/2|||'; shot tall

echo '== mouse on the layout icon'
click() { xdotool mousemove "$ICON_X" "$ICON_Y" click "$1"; }
click 4; expect 'wheel up' 'monocle|1/2|1||'; shot monocle
click 4; expect 'wheel up' 'grid|1/2|||'
click 5; expect 'wheel down' 'monocle|1/2|1||'
click 5; expect 'wheel down' 'tall|1/2|||'
click 5; expect 'wheel down wraps' 'grid|1/2|||'
click 1; expect 'left click resets' 'tall|1/2|||'

echo '== key prefix'
xdotool key super+x; expect 'M-x pressed' 'tall|1/2|||M-x'; shot prefix
xdotool key g; expect 'M-x g' 'grid|1/2|||'
# Every field at once, long counters: look for overlaps in the picture.
setp LAYOUT tall; setp POSITION 10/13; setp HIDDEN 12; setp FLOAT 1; setp KEY_PREFIX M-x; shot all
if grep -q 'ERROR|' "$OUT/bar.log"; then bad 'bar log has errors'; else ok 'no errors in bar log'; fi
stop bar

echo '== module output and steady-state syscalls'
stop xterm1; stop xterm2; stop xmonad; sleep .3
mkfifo "$OUT/fifo"; cat "$OUT/fifo" > "$OUT/frames" & PID[cat]=$!
setp LAYOUT tall; setp POSITION ''; setp HIDDEN ''; setp FLOAT 1; setp KEY_PREFIX ''
trace=(); if type strace &>/dev/null; then
    trace=(strace -f -ttt -e 'trace=process,openat,pipe,pipe2,dup,dup2,dup3,unlink' -o "$OUT/strace")
fi
env PATH="$PFX/bin:$PATH" CFG_BACKEND=dzen2 TMP_DIR="$OUT" FIFO_FILE="$OUT/fifo" RESOURCE_FILE="$OUT/bar.rc" \
    MODULE_CORE_DIR="$PFX/lib/nolifebar" MOD_NAME=MOD_XMONAD \
    "${trace[@]}" bash "$PFX/lib/nolifebar/mod_xmonad" 2> "$OUT/module.log" & job=$!
sleep 2
if ((${#trace[@]})); then module=$(pgrep -P "$job"); else module=$job; fi
mapfile -t kids < <(pgrep -P "$module")
begin=$EPOCHREALTIME; for i in {1..50}; do setp POSITION "$i/50"; done; sleep .5; end=$EPOCHREALTIME
kill -TERM "$module"; wait "$job" 2>/dev/null; sleep .2
stop cat
last=$(tail -n1 "$OUT/frames")
for want in 'xmonadctl default-layout' 'xmonadctl next-layout' 'xmonadctl prev-layout' '/tall.xbm' '50/50' 'float'; do
    if [[ $last == *"$want"* ]]; then ok "frame contains $want"; else bad "frame lacks '$want': $last"; fi
done
if ((${#trace[@]})); then
    # wait4 is Bash supervision and is expected; anything else is a regression.
    calls=$(LC_ALL=C awk -v a="$begin" -v b="$end" '$2>a && $2<b && $3 !~ /^(wait4|<\.\.\.|---|\+\+\+)/ {sub(/\(.*/,"",$3); n[$3]++} END {for (k in n) printf "%s=%d ", k, n[k]}' "$OUT/strace")
    if [[ -z $calls ]]; then ok 'no fork/open/pipe during 50 updates'; else bad "syscalls during 50 updates: $calls"; fi
else echo 'SKIP  strace not found'; fi
leak=0; for p in "${kids[@]}"; do kill -0 "$p" 2>/dev/null && leak=1; done
if ((leak || ${#kids[@]} == 0)); then bad 'module children survived or never started'; else ok 'module children stopped'; fi

echo "== $failed failed; logs and screenshots: $OUT"
((failed == 0))
