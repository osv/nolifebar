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
    assert source.rstrip().endswith('\nmod_run')
    return source[:source.rfind('\nmod_run')] + '\n'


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
                        PATH=str(self.bin) + os.pathsep + os.environ['PATH'])

    def command(self, name, body):
        p = self.bin / name
        p.write_text('#!/usr/bin/env bash\n' + body)
        p.chmod(0o755)

    def run_module(self, name, body, timeout=5):
        r = subprocess.run(['bash', '-c', definitions(name) + body], env=self.env,
                           text=True, capture_output=True, timeout=timeout)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r.stdout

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
output=before
mod_draw_default output 42 no default
printf 'RESULT <%s>\\n' "$output"
mod_draw_default output 42 yes default
printf 'RESULT <%s>\\n' "$output"
''')
        self.assertIn('RESULT <Vol: 42%>\nRESULT <Muted   >\n', out)
        out = self.run_module('network', '''
g_metric_values=([rx]=10 [tx]=20 [ping]=47)
mod_draw_default
''')
        self.assertEqual(out.splitlines()[1:], ['Down:   10KB, Up:   20KB, Ping: 47ms'])
        self.command('nolifebar-xtitle', "printf 'abcdef\\nabcdefghijkl\\n'\n")
        out = self.run_module('xtitle', '''
mod_init_vars
c_max_length=8
mod_draw_default "$FIFO_FILE"
cat "$FIFO_FILE"
''')
        self.assertEqual(out.splitlines()[1:], ['abcdef', 'abcdefg…'])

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
dzen2_draw_h_stacked_bars() { echo WRONG_BACKEND; exit 11; }
plain_draw() { printf 'CPU %s\\n' "$3"; }
draw_fn=plain_draw
g_previous_stats=('cpu 10 0 0 90 0 0 0 0 0 0')
g_current_stats=('cpu 20 0 0 180 0 0 0 0 0 0')
calculate_and_print_usage
''')
        self.assertIn('CPU 10\n', out)

    def test_battery_hotplug_and_clear(self):
        out = self.run_module('battery', '''
mod_init_vars
c_battery_path="$TMP_DIR/batteries"
draw_fn=mod_draw_default
steps=0
read_sleep() {
    steps=$((steps + 1))
    case "$steps" in
        1) [[ $(wc -c < "$FIFO_FILE") == 1 ]] || exit 11
           mkdir -p "$c_battery_path/BAT0"
           printf '75\\n' > "$c_battery_path/BAT0/capacity"
           printf 'Charging\\n' > "$c_battery_path/BAT0/status" ;;
        2) cat "$FIFO_FILE"
           mv "$c_battery_path/BAT0" "$c_battery_path/removed" ;;
        3) [[ $(wc -c < "$FIFO_FILE") == 1 ]] || exit 12
           echo HOTPLUG_OK
           exit 0 ;;
    esac
}
mod_loop
exit 13
''')
        self.assertIn('Battery:  75% [Charging]', out)
        self.assertIn('HOTPLUG_OK', out)

    def test_disk_clicks_keep_process_alive(self):
        code = definitions('disk_io') + '''
c_dzen2_show_short_metric=1
c_visible_metrics_short=()
c_visible_metrics_long=()
mod_draw_dzen2_log_scaled_bar() { printf -v "$1" '%s' history; }
draw_fn=mod_draw_dzen2
mod_draw
while :; do read_sleep .05; done
'''
        p = subprocess.Popen(['bash', '-c', code], env=self.env, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
        try:
            self.assertEqual(p.stdout.readline().strip(), 'Executing Disk IO Plugin')
            drawing = p.stdout.readline()
            self.assertEqual(re.findall(r'kill -SIGUSR[12] (\d+)', drawing), [str(p.pid)] * 2)
            for sig, expected in ((signal.SIGUSR1, 0), (signal.SIGUSR2, 1), (signal.SIGUSR2, 0)):
                p.send_signal(sig)
                self.assertTrue(select.select([p.stdout], [], [], 3)[0], 'missing click response')
                self.assertEqual(p.stdout.readline().strip(),
                                 f'Signal received: c_dzen2_show_short_metric={expected}')
                self.assertIsNone(p.poll())
        finally:
            p.terminate()
            p.communicate(timeout=3)

    def test_parallel_redraws_do_not_interleave_large_records(self):
        fifo = Path(self.env['FIFO_FILE'])
        os.mkfifo(fifo)
        fd = os.open(fifo, os.O_RDWR)
        captured = self.path / 'records'
        with captured.open('wb') as out:
            reader = subprocess.Popen(['cat'], stdin=fd, stdout=out)
            try:
                self.run_module('disk_io', '''
render() {
    printf '%s:' "$1"
    printf '%05000d' 0
    read_sleep .02
    printf ':%s\\n' "$1"
}
mod_write render A &
mod_write render B &
wait
''')
                end = time.monotonic() + 2
                while captured.stat().st_size < 10010 and time.monotonic() < end:
                    time.sleep(.01)
            finally:
                reader.terminate()
                reader.wait(timeout=3)
                os.close(fd)
        self.assertEqual(sorted(captured.read_text().splitlines()),
                         [f'{tag}:' + '0' * 5000 + f':{tag}' for tag in ('A', 'B')])

    def test_cava_range_and_stop_all_stages(self):
        self.env['CFG_BACKEND'] = 'plain'
        self.command('cava', "printf '1;2;\\n'\nexec sleep 30\n")
        for name in ('cava_in', 'cava_out'):
            out = self.run_module(name, '''
mod_init_vars
[[ "$c_height" -gt 0 ]] || exit 11
c_fn_create_file=write_config
write_config() { : > "$1"; }
g_config_file="$TMP_DIR/cava.cfg"
g_fifo="$FIFO_FILE"
draw_fn=cat
sc_start_cava
pids=("$CAVA_SOURCE_PID" "$CAVA_FILTER_PID" "$CAVA_PID")
sc_stop_cava
for pid in "${pids[@]}"; do
    if kill -0 "$pid" 2>/dev/null; then exit 12; fi
done
[[ -z "$CAVA_PID" ]] || exit 13
printf 'CAVA_OK\\n'
''')
            self.assertIn('CAVA_OK', out)

    def test_dependency_checks_follow_renderer(self):
        # Give Bash a controlled PATH with collectors but no backend tools.
        for name in ('bash', 'cat'):
            (self.bin / name).symlink_to(shutil.which(name))
        self.env['PATH'] = str(self.bin)
        self.config.write_text('CFG_BACKEND=plain\nMOD_XTITLE_draw_plain() { printf "custom\\n" > "$1"; }\n')
        out = self.run_module('xtitle', '''
MOD_NAME=MOD_XTITLE
mod_loop() { mod_draw "$FIFO_FILE"; cat "$FIFO_FILE"; exit 0; }
mod_run
''')
        self.assertIn('custom', out)
        out = self.run_module('xkbd', '''
c_metrics=([layout]=English [capslock]=OFF)
output=before
mod_draw_default output
printf 'KEYBOARD %s\\n' "$output"
''')
        self.assertIn('KEYBOARD Eng', out)
        (self.bin / 'nolifebar-xtitle').unlink()
        self.run_module('xworkspaces', 'mod_init_vars\nmod_draw_default\n')


if __name__ == '__main__':
    unittest.main()
