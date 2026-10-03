#!/usr/bin/env python3
"""Regression tests for module contracts, without X11 or hardware collectors."""
import os
from pathlib import Path
import re
import select
import signal
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / 'lib/nolifebar'


def definitions(name):
    source = (CORE / ('mod_' + name)).read_text()
    # Load the real functions and traps, leaving lifecycle control to the test.
    assert source.rstrip().endswith('\ncom_module_run')
    return source[:source.rfind('\ncom_module_run')] + '\n'


class Modules(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='nolifebar-modules-')
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)
        self.config = self.path / 'config.rc'
        self.config.write_text('')
        self.bin = self.path / 'bin'
        self.bin.mkdir()
        for name in ('nolifebar-xtitle', 'nolifebar-xworkspaces', 'nolifebar-kbd',
                     'nolifebar-pa-status', 'pactl', 'cava', 'bc', 'awk',
                     'systemctl', 'journalctl', 'nvidia-smi', 'convert'):
            self.command(name, 'exit 0\n')
        self.env = dict(os.environ, MODULE_CORE_DIR=str(CORE),
                        RESOURCE_FILE=str(self.config), TMP_DIR=str(self.path),
                        FIFO_FILE=str(self.path / 'output'), CFG_BACKEND='dzen2',
                        PATH=str(self.bin) + os.pathsep + str(ROOT / 'bin') + os.pathsep + os.environ['PATH'])

    def command(self, name, body):
        p = self.bin / name
        p.write_text('#!/usr/bin/env bash\n' + body)
        p.chmod(0o755)

    def run_module(self, name, body, timeout=5):
        r = subprocess.run(['bash', '-c', definitions(name) + body], env=self.env,
                           text=True, capture_output=True, timeout=timeout)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r.stdout

    def popup_setup(self, backend):
        self.command('nolifebar-replacer', 'cat\n')
        self.command('popup-backend', backend)
        return '''
CFG_DZEN2_POPUP_CMD=(popup-backend --custom)
com_x11_get_good_tooltip_position() {
    printf '%s %s\\n' "$3" "$4" > "$TMP_DIR/geometry"
    printf -v "$1" 10
    printf -v "$2" 20
}
render_popup() { printf 'BODY %s\\n' "${state:-initial}"; }
'''

    def test_popup_static_and_single(self):
        setup = self.popup_setup('printf "%s\\n" "$@" > "$TMP_DIR/args"\ncat > "$TMP_DIR/frame"\n')
        self.run_module('time', setup + '''
com_dzen2_popup -title Example -width 320 -rows 3 -line_height 20 -delay 6 -render render_popup
''')
        self.assertEqual((self.path / 'geometry').read_text(), '320 80\n')
        args = (self.path / 'args').read_text().splitlines()
        self.assertEqual(args[0], '--custom')
        self.assertEqual(args[args.index('-p') + 1], '6')
        frame = (self.path / 'frame').read_text()
        self.assertIn('^tw()^fn(<POPUP_FN_BIG>)Example\n^cs()\nBODY initial\n', frame)
        self.run_module('time', setup + '''
com_dzen2_popup -height 420 -width 600 -render render_popup
''')
        self.assertEqual((self.path / 'geometry').read_text(), '600 420\n')
        self.assertNotIn('-l', (self.path / 'args').read_text().splitlines())
        self.assertNotIn('^tw()', (self.path / 'frame').read_text())

    def test_popup_refresh_action_and_eof(self):
        setup = self.popup_setup('''
printf '%s\\n' "$BASHPID" > "$TMP_DIR/popup-pid"
frame() {
    while IFS= read -r line; do
        printf '%s\\n' "$line" >> "$TMP_DIR/frames"
        [[ $line == BODY* ]] && return
    done
    exit 12
}
frame
printf 'REFRESH\\n'
frame
printf 'CHANGE value with spaces\\n'
frame
''')
        self.run_module('time', setup + '''
action_popup() { printf '%s\\n' "$1" > "$TMP_DIR/action"; state=changed; }
com_dzen2_popup -render render_popup -on_action action_popup || exit
printf 'AFTER\\n'
''')
        frames = (self.path / 'frames').read_text()
        self.assertEqual(frames.count('BODY initial\n'), 2)
        self.assertEqual(frames.count('BODY changed\n'), 1)
        self.assertEqual((self.path / 'action').read_text(), 'CHANGE value with spaces\n')
        with self.assertRaises(ProcessLookupError):
            os.kill(int((self.path / 'popup-pid').read_text()), 0)

    def test_popup_renderer_failure_cleans_child(self):
        setup = self.popup_setup('''
printf '%s\\n' "$BASHPID" > "$TMP_DIR/popup-pid"
while IFS= read -r line; do :; done
''')
        self.run_module('time', setup + '''
render_popup() { printf 'BODY\\n'; return 7; }
action_popup() { :; }
com_dzen2_popup -render render_popup -on_action action_popup
[[ $? == 7 ]] || exit 11
''')
        if (self.path / 'popup-pid').exists():
            with self.assertRaises(ProcessLookupError):
                os.kill(int((self.path / 'popup-pid').read_text()), 0)

    def test_popup_termination_cleans_child(self):
        setup = self.popup_setup(r'''
printf '%s\n' "$BASHPID" > "$TMP_DIR/popup-pid"
while IFS= read -r line; do
    [[ $line != BODY* ]] || printf 'READY\n'
done
''')
        self.run_module('time', setup + r'''
action_popup() {
    [[ $1 != READY ]] || kill -TERM "$BASHPID"
    return 1
}
com_dzen2_popup -render render_popup -on_action action_popup
[[ $? == 143 ]] || exit 11
''')
        with self.assertRaises(ProcessLookupError):
            os.kill(int((self.path / 'popup-pid').read_text()), 0)

    def test_popup_click_policy_independent_of_handler(self):
        setup = self.popup_setup(r'''
printf '%s\n' "$@" > "$TMP_DIR/args"
while IFS= read -r line; do
    [[ $line != BODY* ]] || break
done
# An unknown command must not try to execute an empty callback.
printf 'UNKNOWN\nREFRESH\n'
while IFS= read -r line; do
    [[ $line != BODY* ]] || break
done
''')
        for options, binding in (
                ('-on_left_click refresh', 'button1=print:REFRESH'),
                ('-on_action action_popup', 'button1=exit'),
                ('-on_left_click refresh -on_action action_popup', 'button1=print:REFRESH')):
            with self.subTest(options=options):
                self.run_module('time', setup + '''
action_popup() { return 1; }
com_dzen2_popup -render render_popup ''' + options + '\n')
                args = (self.path / 'args').read_text().splitlines()
                self.assertEqual(args[args.index('-e') + 1],
                                 'onstart=uncollapse;' + binding + ';button3=exit')

    def test_popup_renderer_arguments(self):
        setup = self.popup_setup('cat > "$TMP_DIR/frame"\n')
        self.run_module('time', setup + r'''
render_popup() { printf '<%s>\n' "$@"; }
com_dzen2_popup -render render_popup -- 'two words' '' '-height' $'line1\nline2'
''')
        self.assertTrue((self.path / 'frame').read_text().endswith(
            '<two words>\n<>\n<-height>\n<line1\nline2>\n'))

    def test_popup_rejects_invalid_options(self):
        setup = self.popup_setup('exit 99\n')
        self.run_module('time', setup + '''
for options in '-width 0' '-on_left_click unknown' '-height 420 -rows 2' '-title X -height 420' '-rows bad' '-render missing' '-title'; do
    com_dzen2_popup -render render_popup $options
    [[ $? == 2 ]] || exit 11
done
''')
        self.assertFalse((self.path / 'geometry').exists())

    def test_all_modules_preserve_config(self):
        self.config.write_text('CFG_HEIGHT=30\nCFG_POPUP_LINE_HEIGHT=17\n'
                               'CFG_DZEN2_POPUP_CMD=(custom-popup --flag)\n'
                               'CFG_STATUS_BAR_CMD=(custom-bar --flag)\n')
        for p in sorted(CORE.glob('mod_*')):
            if p.suffix:  # Ignore backup files.
                continue
            with self.subTest(module=p.name):
                output = self.run_module(p.name[4:], '''
printf 'CONFIG %s %s %s\\n' "$CFG_POPUP_LINE_HEIGHT" "${CFG_DZEN2_POPUP_CMD[*]}" "${CFG_STATUS_BAR_CMD[*]}"
''')
                self.assertIn('CONFIG 17 custom-popup --flag custom-bar --flag\n', output)

    def test_fallbacks(self):
        out = self.run_module('pulse', '''
mod_draw_default 42 no default
mod_draw_default 42 yes default
''')
        self.assertIn('Vol: 42%\nMuted   \n', out)
        out = self.run_module('network', '''
g_network_metric_values=([rx]=10 [tx]=20 [ping]=47)
mod_draw_default
''')
        self.assertEqual(out.splitlines(), ['Down:   10KB, Up:   20KB, Ping: 47ms'])
        self.command('nolifebar-xtitle', "printf 'abcdef\\nabcdefghijkl\\n'\n")
        out = self.run_module('xtitle', '''
mod_init_vars
c_max_length=8
nolifebar-xtitle | xtitle_truncate_text "$c_ellipsis" "$c_max_length"
''')
        self.assertEqual(out.splitlines(), ['abcdef', 'abcdefg…'])

    def test_network_ping_loss_and_recovery(self):
        self.env.update(LC_ALL='C.utf8', LANGUAGE='uk:ru')
        self.command('ping', '''
[[ $LC_ALL == C && " $* " == *' -O '* && " $* " == *' -n '* ]] || exit 12
printf '%s\\n' \
    'PING example (192.0.2.1) 56(84) bytes of data.' \
    '64 bytes from 192.0.2.1: icmp_seq=1 ttl=64 time=47.8 ms' \
    'no answer yet for icmp_seq=2' \
    '64 bytes from 192.0.2.1: icmp_seq=3 ttl=64 time=21.5 ms' \
    'From 192.0.2.2 icmp_seq=4 Destination Host Unreachable'
printf '%s\\n' 'ping: sendmsg: Network is unreachable' >&2
printf '%s\\n' \
    '64 bytes from 192.0.2.1: icmp_seq=6 ttl=64 time<1 ms' \
    '64 bytes from 192.0.2.1: icmp_seq=7 ttl=64 time=invalid ms'
''')
        out = self.run_module('network', '''
c_ping_host=example
c_ping_interval=7
c_ping_params=(-W 2)
exec {_com_event_wait_fd}</dev/null
com_snapshot_emit() { printf '%s\\n' "${g_network_aux[ping]}"; }
network_run_ping_cmd
''')
        self.assertEqual(out.splitlines(), ['47', '--', '21', '--', '--', '1'])

    def test_pactl_parser_locale_is_scoped(self):
        (self.bin / 'awk').unlink()
        self.env.update(LC_ALL='C.utf8', LANGUAGE='uk:ru')
        self.command('pactl', '''
case $1 in
    info)
        [[ $LC_ALL == C ]] || exit 11
        printf 'Default Source: test-source\\n' ;;
    get-sink-volume)
        [[ $LC_ALL == C ]] || exit 12
        printf 'Volume: front-left: 100 / 42%% / 0 dB\\n' ;;
    set-sink-volume) printf '%s\\n' "$*" ;;
esac
''')
        out = self.run_module('cava_in', '''
mod_init_vars
cava_in_default_create_config "$TMP_DIR/cava-config"
printf '%s\\n' "$LC_ALL"
''')
        self.assertEqual(out.splitlines()[-1], 'C.utf8')
        self.assertIn('source = "test-source"', (self.path / 'cava-config').read_text())
        out = self.run_module('pulse', '''
g_pulse_sink=test-sink
c_toggle_volume_min=10
pulse_toggle_volume_level
printf '%s %s\\n' "$g_pulse_toggle_volume" "$LC_ALL"
''')
        self.assertEqual(out.splitlines(), ['set-sink-volume test-sink 10%', '42 C.utf8'])

    def test_openvpn_does_not_parse_journal_language(self):
        self.env.update(LC_ALL='C.utf8', LANGUAGE='uk:ru')
        self.command('systemctl', '''
[[ $LC_ALL == C ]] || exit 11
if [[ -f $TMP_DIR/queried ]]; then
    printf 'inactive\\n'
else
    touch "$TMP_DIR/queried"
    printf 'active\\n'
fi
''')
        self.command('journalctl', "printf 'Службу зупинено\\n'\n")
        out = self.run_module('openvpn', '''
c_services=(test)
c_service_prefix=openvpn-
com_snapshot_emit() { printf '%s\\n' "${g_openvpn_services_status[test]}"; }
mod_collect
''')
        self.assertEqual(out.splitlines(), ['ON', 'OFF'])

    def test_memory_segments_and_swap_accounting(self):
        out = self.run_module('mem', '''
g_mem_stats=(
    [mem_total]=1000 [mem_free]=200 [mem_available]=400
    [mem_buffers]=30 [mem_cached_raw]=300 [mem_shared]=50
    [mem_sreclaimable]=40 [zfs_arc_size]=150
    [mem_swap_total]=500 [mem_swap_free]=350 [mem_swap_cache]=40
)
mem_calculate_stats || exit 11
printf '%s\\n' "${g_mem_stats[mem_cached]} ${g_mem_stats[mem_used]} ${g_mem_stats[mem_used_without_arc]} ${g_mem_stats[mem_used_other]} ${g_mem_stats[used_percentage]} ${g_mem_stats[mem_used_swap]}"
printf '%s\\n' "$((g_mem_stats[mem_free] + g_mem_stats[zfs_arc_size] + g_mem_stats[mem_used_other] + g_mem_stats[mem_shared] + g_mem_stats[mem_buffers] + g_mem_stats[mem_cached]))"
g_mem_stats[zfs_arc_size]=0
g_mem_stats[mem_available]=0
mem_calculate_stats || exit 12
printf '%s\\n' "${g_mem_stats[mem_used_without_arc]} ${g_mem_stats[mem_used_other]} ${g_mem_stats[used_percentage]} ${g_mem_stats[mem_available]}"
g_mem_stats[zfs_arc_size]=600
if mem_calculate_stats; then exit 13; fi
''')
        self.assertEqual(out.splitlines()[-3:],
                         ['290 480 330 280 33 150', '1000', '480 430 48 0'])

    def test_config_override_names(self):
        self.env['RESOURCE_FILE'] = str(CORE / 'cfg-top-bar.rc')
        out = self.run_module('network', '''
mod_init_vars
MOD_NETWORK_init_vars
printf 'CONFIG %s %s %s\\n' "$c_rx_min_log_scale" "$c_interval" "$c_interface"
''')
        self.assertIn('CONFIG 2 2 [ew]*\n', out)
        for name in ('mem', 'cpu_bars'):
            out = self.run_module(name, f'''
mod_init_vars
c_interval=99
MOD_{name.upper()}_init_vars
printf 'INTERVAL %s\\n' "$c_interval"
''')
            self.assertNotIn('INTERVAL 99', out)

    def test_default_template_has_no_accidental_clear(self):
        self.env['RESOURCE_FILE'] = str(CORE / 'cfg-top-bar.rc')
        out = self.run_module('time', '''
sleep() { :; }
MAIN_format_template
''')
        self.assertIn('{out_time}', out.splitlines()[-1])
        self.assertFalse(out.endswith('\n\n'))

    def test_cpu_custom_backend_does_not_build_dzen_graphics(self):
        self.env['CFG_BACKEND'] = 'plain'
        out = self.run_module('cpu_bars', '''
mod_init_vars
com_dzen2_draw_h_stacked_bars() { echo WRONG_BACKEND; exit 11; }
plain_draw() { printf 'CPU %s\\n' "$3"; }
_com_module_draw_fn=plain_draw
g_cpu_bars_previous_stats=('cpu 10 0 0 90 0 0 0 0 0 0')
g_cpu_bars_current_stats=('cpu 20 0 0 180 0 0 0 0 0 0')
cpu_bars_calculate_and_print_usage
''')
        self.assertIn('CPU 10\n', out)

    def test_battery_hotplug_and_clear(self):
        out = self.run_module('battery', '''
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
           printf '75\\n' > "$c_battery_path/BAT0/capacity"
           printf 'Charging\\n' > "$c_battery_path/BAT0/status" ;;
        2) mv "$c_battery_path/BAT0" "$c_battery_path/removed" ;;
        3) [[ ${g_battery_info[missing]} == 1 ]] || exit 12
           echo HOTPLUG_OK
           exit 0 ;;
    esac
}
mod_collect
exit 13
''')
        self.assertIn('Battery:  75% [Charging]', out)
        self.assertIn('HOTPLUG_OK', out)

    def test_disk_clicks_keep_process_alive(self):
        code = definitions('disk_io') + '''
g_disk_io_show_short_metric=1
c_visible_metrics_short=()
c_visible_metrics_long=()
disk_io_draw_dzen2_log_scaled_bar() { printf -v "$1" 'history-%s' "$g_disk_io_show_short_metric"; }
_com_module_draw_fn=mod_draw_dzen2
com_module_draw
while :; do com_legacy_wait .05 com_module_draw; done
'''
        p = subprocess.Popen(['bash', '-c', code], env=self.env, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
        try:
            self.assertEqual(p.stderr.readline().strip(), 'Executing Disk IO Plugin')
            drawing = p.stdout.readline()
            self.assertEqual(re.findall(r'kill -SIGUSR[12] (\d+)', drawing), [str(p.pid)] * 2)
            for sig, expected in ((signal.SIGUSR1, 0), (signal.SIGUSR2, 1), (signal.SIGUSR2, 0)):
                p.send_signal(sig)
                self.assertTrue(select.select([p.stderr], [], [], 3)[0], 'missing click response')
                self.assertEqual(p.stderr.readline().strip(),
                                 f'Signal received: g_disk_io_show_short_metric={expected}')
                deadline = time.monotonic() + 2
                frame = Path(self.env['FIFO_FILE'])
                while time.monotonic() < deadline:
                    if frame.exists() and f'history-{expected}' in frame.read_text():
                        break
                    time.sleep(.01)
                else:
                    self.fail('click did not produce a frame in the main loop')
                self.assertIsNone(p.poll())
        finally:
            p.terminate()
            p.communicate(timeout=3)

    def test_click_during_large_frame_is_redrawn_by_main_process(self):
        fifo = Path(self.env['FIFO_FILE'])
        os.mkfifo(fifo)
        fd = os.open(fifo, os.O_RDWR)
        captured = self.path / 'records'
        with captured.open('wb') as out:
            reader = subprocess.Popen(['cat'], stdin=fd, stdout=out)
            try:
                output = self.run_module('disk_io', '''
g_disk_io_show_short_metric=1
calls=0
render() {
    local mode="$g_disk_io_show_short_metric"
    calls=$((calls + 1))
    printf '%s:%s:' "$BASHPID" "$mode"
    printf '%05000d' 0
    if ((calls == 1)); then kill -USR1 "$$"; fi
    printf ':%s\\n' "$mode"
}
com_legacy_publish render
printf 'WRITER %s CALLS %s\\n' "$$" "$calls"
''')
                end = time.monotonic() + 2
                while captured.read_bytes().count(b'\n') < 2 and time.monotonic() < end:
                    time.sleep(.01)
            finally:
                reader.terminate()
                reader.wait(timeout=3)
                os.close(fd)
        owner = re.search(r'WRITER (\d+) CALLS 2', output)
        self.assertIsNotNone(owner, output)
        self.assertEqual(captured.read_text().splitlines(),
                         [f'{owner[1]}:{mode}:' + '0' * 5000 + f':{mode}' for mode in (1, 0)])
        self.assertFalse(Path(str(fifo) + '.lock').exists())

    def test_wait_handles_click_without_advancing_sampling_deadline(self):
        out = self.run_module('disk_io', '''
g_disk_io_show_short_metric=1
render() { printf '%s\\n' "$g_disk_io_show_short_metric"; }
# An already pending click must be serviced even before entering read.
kill -USR1 "$$"
start=${EPOCHREALTIME/./}
com_legacy_wait .1 render
elapsed=$(( ${EPOCHREALTIME/./} - start ))
[[ "$elapsed" -ge 90000 && "$elapsed" -lt 1000000 ]] || exit 11
[[ "$_com_legacy_redraw_pending" == 0 ]] || exit 12
cat "$FIFO_FILE"
''')
        self.assertEqual(out.splitlines()[-1], '0')

    def test_cpu_redraw_uses_last_complete_sample(self):
        self.env['CFG_BACKEND'] = 'plain'
        out = self.run_module('cpu_bars', '''
mod_init_vars
g_cpu_bars_previous_stats=('cpu 10 0 0 90 0 0 0 0 0 0')
g_cpu_bars_current_stats=('cpu 20 0 0 180 0 0 0 0 0 0')
render() { printf '%s %s\\n' "$3" "$g_cpu_bars_show_total_only"; }
_com_module_draw_fn=render
cpu_bars_calculate_and_print_usage
# The next sampling interval may have a new baseline but no new final sample.
g_cpu_bars_previous_stats=('cpu 40 0 0 360 0 0 0 0 0 0')
kill -USR1 "$$"
com_legacy_wait .01 cpu_bars_redraw
cat "$FIFO_FILE"
''')
        self.assertEqual(out.splitlines()[-2:], ['10 0', '10 1'])

    def test_stream_read_preserves_partial_lines_across_clicks_and_timeouts(self):
        code = definitions('disk_io') + '''
g_disk_io_show_short_metric=1
sample=initial
render() { printf '%s|%s\\n' "$sample" "$g_disk_io_show_short_metric"; }
while com_legacy_read_line record render; do
    sample="$record"
    com_legacy_publish render
done
printf 'EOF\\n'
'''
        p = subprocess.Popen(['bash', '-c', code], env=self.env, stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        def frame(expected):
            end = time.monotonic() + 2
            target = Path(self.env['FIFO_FILE'])
            while time.monotonic() < end:
                if target.exists() and target.read_text() == expected:
                    return
                time.sleep(.01)
            self.fail(f'missing frame {expected!r}')
        try:
            self.assertEqual(p.stderr.readline().strip(), 'Executing Disk IO Plugin')
            p.stdin.write('complete\n'); p.stdin.flush()
            frame('complete|1\n')
            p.stdin.write('part'); p.stdin.flush()
            time.sleep(.05)
            p.send_signal(signal.SIGUSR1)
            frame('complete|0\n')
            # Exercise a timeout with a still incomplete record as well.
            time.sleep(.3)
            p.stdin.write('ial\n'); p.stdin.flush()
            frame('partial|0\n')
            p.stdin.close(); p.stdin = None
            stdout, stderr = p.communicate(timeout=2)
            self.assertEqual(p.returncode, 0, stderr)
            self.assertEqual(stdout, 'EOF\n')
        finally:
            if p.poll() is None:
                p.terminate(); p.communicate(timeout=3)


    def test_click_handlers_only_request_redraw(self):
        for name in ('disk_io', 'network', 'nvidia', 'cpu_bars'):
            with self.subTest(module=name):
                self.run_module(name, '''
mod_init_vars
com_module_draw() { exit 90; }
update() { exit 91; }
kill -USR1 "$$"
[[ "$_com_legacy_redraw_pending" == 1 && ! -e "$FIFO_FILE" ]] || exit 92
''')

    def test_nvidia_idle_click_keeps_collector_and_latest_sample(self):
        self.command('nvidia-smi', 'exec cat\n')
        Path(self.env['FIFO_FILE']).touch()
        code = definitions('nvidia') + '''
mod_init_vars
render() { printf '%s|%s\\n' "${g_nvidia_metric_values[power.draw]:-none}" "$g_nvidia_dzen2_show_short_metric"; }
_com_module_draw_fn=render
mod_loop
printf 'EOF\\n'
'''
        p = subprocess.Popen(['bash', '-c', code], env=self.env, stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        def frame(expected):
            end = time.monotonic() + 2
            target = Path(self.env['FIFO_FILE'])
            while time.monotonic() < end:
                if target.exists() and target.read_text().endswith(expected):
                    return
                time.sleep(.01)
            self.fail(f'missing GPU frame {expected!r}')
        try:
            frame('none|1\n')
            sample = '0, Mock GPU, 10, 24.15, 100, 60, 40, 10, 50, 0, 0, 100, 200\n'
            p.stdin.write(sample); p.stdin.flush()
            frame('24|1\n')
            p.send_signal(signal.SIGUSR1)
            frame('24|0\n')
            self.assertIsNone(p.poll())
            p.stdin.write(sample.replace('24.15', '31.25')); p.stdin.flush()
            frame('31|0\n')
            p.stdin.close(); p.stdin = None
            stdout, stderr = p.communicate(timeout=3)
            self.assertEqual(p.returncode, 1, stderr)
            self.assertIn('no restart', stderr)
        finally:
            if p.poll() is None:
                p.terminate(); p.communicate(timeout=3)

    def test_cava_range_and_stop_all_stages(self):
        self.env['CFG_BACKEND'] = 'plain'
        self.command('cava', "printf '1;2;\\n'\nexec sleep 30\n")
        for name in ('cava_in', 'cava_out'):
            out = self.run_module(name, '''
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
printf 'g_shared_cava_ok\\n'
''')
            self.assertIn('g_shared_cava_ok', out)

    def test_dependency_checks_follow_renderer(self):
        # Give Bash a controlled PATH with collectors but no backend tools.
        for name in ('bash', 'cat'):
            (self.bin / name).symlink_to(shutil.which(name))
        self.env['PATH'] = str(self.bin)
        self.config.write_text('CFG_BACKEND=plain\nMOD_XTITLE_draw_plain() { printf "custom\\n"; }\n')
        out = self.run_module('xtitle', '''
MOD_NAME=MOD_XTITLE
mod_loop() { com_module_draw title; exit 0; }
com_module_run
''')
        self.assertIn('custom', out)
        out = self.run_module('xkbd', '''
g_xkbd_metrics=([layout]=English [capslock]=OFF)
mod_draw_default
''')
        self.assertIn('Eng', out)
        (self.bin / 'nolifebar-xtitle').unlink()
        self.run_module('xworkspaces', 'mod_init_vars\nmod_draw_default\n')


if __name__ == '__main__':
    unittest.main()
