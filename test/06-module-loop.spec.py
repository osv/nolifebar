#!/usr/bin/env python3
"""Event transport and real module integration, no GPU/audio/X11 required."""
import fcntl
import importlib.util
import os
from pathlib import Path
import select
import signal
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / 'lib/nolifebar'
BROKER = os.environ.get('MODULE_LOOP_BIN', str(ROOT / 'bin/nolifebar-module-loop'))
spec = importlib.util.spec_from_file_location('modules', ROOT / 'test/03-modules.spec.py')
modules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(modules)


def until(predicate, timeout=3):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = predicate()
        if result:
            return result
        time.sleep(.005)
    raise AssertionError('condition not reached before deadline')


class Fixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='nolifebar-events-')
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name)
        self.fifo = self.path / 'output'
        os.mkfifo(self.fifo)
        self.output = os.open(self.fifo, os.O_RDWR | os.O_NONBLOCK)
        self.addCleanup(os.close, self.output)
        self.bytes = b''
        self.env = dict(os.environ, MODULE_CORE_DIR=str(CORE), TMP_DIR=str(self.path),
                        RESOURCE_FILE=str(self.path / 'config'), FIFO_FILE=str(self.fifo),
                        CFG_BACKEND='plain', PATH=str(ROOT / 'bin') + ':' + os.environ['PATH'])
        (self.path / 'config').write_text('')

    def stop(self, p):
        if p.poll() is None:
            p.terminate()
        try:
            p.communicate(timeout=3)
        except subprocess.TimeoutExpired:
            p.kill()
            p.communicate(timeout=3)

    def output_bytes(self):
        while True:
            try:
                b = os.read(self.output, 65536)
                if not b:
                    break
                self.bytes += b
            except BlockingIOError:
                break
        return self.bytes

    def frame(self, frame):
        return until(lambda: frame in self.output_bytes())

    def shell(self, code):
        p = subprocess.Popen(['bash', '-c', code], env=self.env, stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.stop, p)
        return p

    def command(self, name, body):
        bindir = self.path / 'bin'
        bindir.mkdir(exist_ok=True)
        p = bindir / name
        p.write_text('#!/usr/bin/env bash\n' + body)
        p.chmod(0o755)
        self.env['PATH'] = str(bindir) + ':' + self.env['PATH']


class BrokerTests(Fixture):
    def broker(self, *args, source=True):
        r, self.source = os.pipe()
        self.addCleanup(os.close, self.source)
        cmd = [BROKER, '--output', str(self.fifo)]
        if source:
            cmd += ['--source-fd', str(r)]
        self.p = subprocess.Popen(cmd + list(args), pass_fds=(r,), stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        os.close(r)
        self.addCleanup(self.stop, self.p)
        self.events = b''
        self.assertEqual(self.event(), b'R')
        return self.p

    def event(self, timeout=3):
        deadline = time.monotonic() + timeout
        while len(self.events) < 8 or len(self.events) < 8 + int(self.events[:8]):
            remaining = deadline - time.monotonic()
            self.assertGreater(remaining, 0, 'event timeout')
            self.assertTrue(select.select([self.p.stdout], [], [], remaining)[0], 'event timeout')
            b = os.read(self.p.stdout.fileno(), 65545)
            self.assertTrue(b, 'broker closed event channel')
            self.events += b
        length = int(self.events[:8])
        event, self.events = self.events[8:8 + length], self.events[8 + length:]
        return event

    def reply(self, frame=b''):
        self.p.stdin.write(b'F' + frame + b'\0')
        self.p.stdin.flush()

    def test_partial_input_and_pending_click_before_ack(self):
        self.broker()
        os.write(self.source, b'part')
        self.p.send_signal(signal.SIGUSR1)
        time.sleep(.02)
        self.reply()
        self.assertEqual(self.event(), b'1')
        self.reply(b'cached\n')
        self.frame(b'cached\n')
        os.write(self.source, b'ial\n')
        self.assertEqual(self.event(), b'Dpartial')

    def test_latest_snapshot_and_click_priority_under_load(self):
        self.broker()
        os.write(self.source, b''.join(f'{i}\n'.encode() for i in range(1000)))
        self.p.send_signal(signal.SIGUSR2)
        time.sleep(.03)  # keep the initial callback busy while the source is drained
        self.reply()
        self.assertEqual(self.event(), b'2')
        self.reply()
        self.assertEqual(self.event(), b'D999')

    def test_slow_fifo_keeps_partial_frame_and_replaces_pending_frame(self):
        fcntl.fcntl(self.output, fcntl.F_SETPIPE_SZ, 4096)
        self.broker()
        first = b'A' * 60000 + b'\n'
        self.reply(first)
        time.sleep(.03)
        for value in (b'B', b'C'):
            os.write(self.source, value + b'\n')
            self.assertEqual(self.event(), b'D' + value)
            self.reply(value * 10000 + b'\n')
        self.p.send_signal(signal.SIGUSR1)
        self.assertEqual(self.event(), b'1')
        self.reply()
        until(lambda: self.output_bytes().endswith(b'C' * 10000 + b'\n'))
        self.assertEqual(self.bytes, first + b'C' * 10000 + b'\n')

    def test_bad_records_are_dropped_and_next_record_recovers(self):
        self.broker()
        self.reply()
        os.write(self.source, b'a\0bad\n' + b'x' * 65537 + b'\ngood\n')
        self.assertEqual(self.event(), b'Dgood')

    def test_snapshot_source_accepts_newlines_inside_record(self):
        self.broker('--nul-source')
        self.reply()
        os.write(self.source, b'a\tb\tc\nd\te\tf\n\0')
        self.assertEqual(self.event(), b'Da\tb\tc\nd\te\tf\n')

    def test_timer_wakes_without_polling_or_input(self):
        self.broker('--interval-ms', '80', source=False)
        self.reply()
        started = time.monotonic()
        self.assertEqual(self.event(), b'T')
        self.assertGreater(time.monotonic() - started, .04)
        self.reply()
        self.p.send_signal(signal.SIGUSR1)
        self.assertEqual(self.event(), b'1')

    def test_eof_delivers_complete_sample_and_drops_partial_tail(self):
        self.broker()
        os.write(self.source, b'complete\npartial')
        # Close the producer while retaining the descriptor for fixture cleanup.
        replacement = os.open('/dev/null', os.O_WRONLY)
        os.dup2(replacement, self.source)
        os.close(replacement)
        self.reply()
        self.assertEqual(self.event(), b'Dcomplete')
        self.reply(b'complete\n')
        self.assertEqual(self.event(), b'E')
        self.assertEqual(self.output_bytes(), b'complete\n')
        self.reply()
        self.assertEqual(self.p.wait(timeout=2), 0, self.p.stderr.read())

    def test_oversized_renderer_reply_fails_without_hanging(self):
        self.broker()
        try:
            self.reply(b'x' * 65537 + b'\n')
        except BrokenPipeError:
            pass
        self.assertEqual(self.p.wait(timeout=2), 1)

    def test_renderer_incomplete_record_is_error(self):
        self.broker()
        self.reply(b'no newline')
        self.assertEqual(self.p.wait(timeout=2), 1)
        self.assertIn(b'incomplete frame', self.p.stderr.read())


class IntegrationTests(Fixture):
    def test_idle_partial_source_clicks_and_stable_processes(self):
        p = self.shell('''source "$MODULE_CORE_DIR/functions"
sample=initial
view=0
mod_collect() { exec cat; }
mod_on_data() { sample=$1; }
mod_on_action() { view=$((1-view)); }
mod_render() { printf '%s:%s:%s\\n' "$sample" "$view" "$$"; }
mod_events
''')
        self.frame(f'initial:0:{p.pid}\n'.encode())
        children_file = Path(f'/proc/{p.pid}/task/{p.pid}/children')
        children = children_file.read_text().split()
        self.assertEqual(len(children), 2)
        p.stdin.write(b'part'); p.stdin.flush()
        for view in (1, 0, 1):
            self.bytes = b''
            p.send_signal(signal.SIGUSR1)
            self.frame(f'initial:{view}:{p.pid}\n'.encode())
        p.stdin.write(b'ial\n'); p.stdin.flush()
        self.frame(f'partial:1:{p.pid}\n'.encode())
        self.assertEqual(children_file.read_text().split(), children)
        p.terminate(); p.communicate(timeout=3)
        for pid in children:
            self.assertFalse(Path(f'/proc/{pid}').exists(), f'child {pid} leaked')

    def test_rapid_clicks_after_updates_do_not_depend_on_bash_traps(self):
        p = self.shell('''source "$MODULE_CORE_DIR/functions"
sample=initial
view=0
mod_collect() { exec cat; }
mod_on_data() { sample=$1; }
mod_on_action() { view=$((1-view)); }
mod_render() { printf '%s:%s:%s\\n' "$sample" "$view" "$$"; }
mod_events
''')
        self.frame(f'initial:0:{p.pid}\n'.encode())
        pending = b''
        def receive():
            nonlocal pending
            while b'\n' not in pending:
                self.assertTrue(select.select([self.output], [], [], 2)[0], 'lost event wakeup')
                pending += os.read(self.output, 65536)
            frame, pending = pending.split(b'\n', 1)
            return frame
        for i in range(500):
            p.stdin.write(f'{i}\n'.encode()); p.stdin.flush()
            self.assertEqual(receive(), f'{i}:{i % 2}:{p.pid}'.encode())
            p.send_signal(signal.SIGUSR1)
            self.assertEqual(receive(), f'{i}:{1-i % 2}:{p.pid}'.encode())

    def test_worker_failure_stops_collector_and_broker(self):
        p = self.shell('''source "$MODULE_CORE_DIR/functions"
mod_collect() { exec cat; }
mod_on_data() { :; }
mod_render() { printf '%s\\n' "$BASHPID"; }
mod_events
''')
        until(lambda: b'\n' in self.output_bytes())
        worker = int(self.bytes.splitlines()[0])
        self.assertNotEqual(worker, p.pid)
        children = Path(f'/proc/{p.pid}/task/{p.pid}/children').read_text().split()
        os.kill(worker, signal.SIGKILL)
        _, err = p.communicate(timeout=3)
        self.assertEqual(p.returncode, 1, err)
        for pid in children:
            self.assertFalse(Path(f'/proc/{pid}').exists(), f'child {pid} leaked')

    def test_interrupted_read_with_complete_bytes_and_utf8(self):
        p = self.shell('''source "$MODULE_CORE_DIR/functions"
# Model an interrupted read that already consumed all requested bytes.
read() {
    builtin read "$@"
    local result=$?
    if [[ " $* " == *' -N '* && $result == 0 ]]; then return 138; fi
    return "$result"
}
sample=initial
mod_collect() { exec cat; }
mod_on_data() { sample=$1; }
mod_render() { printf '%s\\n' "$sample"; }
mod_events
''')
        self.frame(b'initial\n')
        p.stdin.write('Київ 🐈\n'.encode()); p.stdin.flush()
        self.frame('Київ 🐈\n'.encode())
        p.send_signal(signal.SIGUSR1)
        self.assertIsNone(p.poll())

    def test_click_during_render_does_not_change_inflight_state(self):
        p = self.shell('''source "$MODULE_CORE_DIR/functions"
view=0
mod_collect() { exec cat; }
mod_on_data() { :; }
mod_on_action() { view=$((1-view)); }
mod_render() {
    printf '%s:' "$view"
    printf '%05000d' 0
    if ((view == 0)); then kill -USR1 "$$"; fi
    printf ':%s\\n' "$view"
}
mod_events
''')
        self.frame(b'1:' + b'0' * 5000 + b':1\n')
        self.assertEqual(self.bytes, b'0:' + b'0' * 5000 + b':0\n1:' + b'0' * 5000 + b':1\n')
        self.assertIsNone(p.poll())

    def test_snapshot_roundtrip_without_code_evaluation(self):
        marker = self.path / 'bad'
        code = '''source "$MODULE_CORE_DIR/functions"
declare -A values=([empty]='' [spaces]=' a b ' [escape]=$'one\\ttwo\\nthree%0A' [code]='$(touch MARKER)')
array=('' ' a ' $'b\\nc')
exec {snapshot_fd}< <(mod_snapshot_emit values array)
IFS= read -r -d '' snapshot <&$snapshot_fd
values=([stale]=old); array=(old stale)
mod_snapshot_read "$snapshot" values array || exit 11
[[ ${values[spaces]} == ' a b ' && ${values[empty]+set} == set && ! ${values[stale]+set} ]] || exit 12
[[ ${values[escape]} == $'one\\ttwo\\nthree%0A' && ${array[2]} == $'b\\nc' && ${#array[@]} == 3 ]] || exit 13
'''.replace('MARKER', str(marker))
        p = self.shell(code)
        _, err = p.communicate(timeout=3)
        self.assertEqual(p.returncode, 0, err)
        self.assertFalse(marker.exists())

    def test_time_starts_before_fifo_reader_and_keeps_handling_clicks(self):
        # Match launcher order: module starts before the multiplexer opens FIFO.
        replacement = os.open('/dev/null', os.O_RDONLY)
        os.dup2(replacement, self.output)
        os.close(replacement)
        p = self.shell(modules.definitions('time') + '''
mod_init_vars
draw_fn=mod_draw_dzen2
mod_loop
''')
        # Wait for the broker to open the FIFO, without creating a reader here.
        def broker_opened_fifo():
            if p.poll() is not None:
                _, err = p.communicate()
                self.fail(f'time module exited before reader attached: {err!r}')
            for fd in Path(f'/proc/{p.pid}/fd').iterdir():
                try:
                    if os.readlink(fd) == str(self.fifo):
                        return True
                except FileNotFoundError:
                    pass
            return False
        until(broker_opened_fifo)
        time.sleep(.6)  # Also exercise the first timer tick without a consumer.
        self.assertIsNone(p.poll())
        p.send_signal(signal.SIGUSR1)
        reader = os.open(self.fifo, os.O_RDONLY | os.O_NONBLOCK)
        os.dup2(reader, self.output)
        os.close(reader)
        self.frame(time.strftime('%Y-%m-%d').encode())
        self.assertIn(f'kill -SIGUSR1 {p.pid}'.encode(), self.bytes)
        self.assertIsNone(p.poll())

    def test_time_toggle_without_waiting_for_timer(self):
        p = self.shell(modules.definitions('time') + '''
mod_init_vars
draw_fn=mod_draw_default
mod_loop
''')
        until(lambda: b'\n' in self.output_bytes())
        self.bytes = b''
        started = time.monotonic()
        p.send_signal(signal.SIGUSR1)
        self.frame(time.strftime('%Y-%m-%d').encode())
        self.assertLess(time.monotonic() - started, .4)

    def test_cava_frame_and_legacy_renderers_pause_resume(self):
        self.command('pactl', 'exit 0\n')
        self.command('cava', '''printf 'start\\n' >> "$TMP_DIR/starts"
echo "$BASHPID" >> "$TMP_DIR/cava-pids"
printf '1;2;\\n'
exec sleep 30
''')
        for legacy in (False, True):
            with self.subTest(legacy=legacy):
                self.bytes = b''
                renderer = '''MOD_CAVA_draw_frame_plain() { printf 'frame:%s\\n' "$1"; }'''
                if legacy:
                    renderer = '''MOD_CAVA_draw_plain() { while IFS= read -r line; do printf 'legacy:%s\\n' "$line"; done; }'''
                p = self.shell(modules.definitions('cava_out') + renderer + '''
MOD_NAME=MOD_CAVA
mod_init_vars
write_config() { : > "$1"; }
c_fn_create_file=write_config
mod_loop
''')
                self.frame(b'legacy:1,2\n' if legacy else b'frame:1,2\n')
                pid = (self.path / 'cava-pids').read_text().splitlines()[-1]
                p.send_signal(signal.SIGUSR2)
                until(lambda: not Path(f'/proc/{pid}').exists())
                count = len((self.path / 'starts').read_text().splitlines())
                time.sleep(.05)
                self.assertEqual(len((self.path / 'starts').read_text().splitlines()), count)
                p.send_signal(signal.SIGUSR2)
                until(lambda: len((self.path / 'starts').read_text().splitlines()) == count + 1)
                p.terminate(); p.communicate(timeout=3)

    def test_cpu_sampler_is_separate_and_click_reuses_complete_sample(self):
        p = self.shell(modules.definitions('cpu_bars') + '''
mod_init_vars
c_adaptive_bars=0
c_interval=.02
counter=0
get_cpu_stats() {
    counter=$((counter + 1))
    local -n result=$1
    result=("cpu $((counter*10)) 0 0 $((counter*90)) 0 0 0 0 0 0")
    printf '%s\\n' "$BASHPID" > "$TMP_DIR/sampler-pid"
}
render() { printf 'cpu:%s:%s\\n' "$3" "$g_show_total_only"; }
draw_fn=render
mod_loop
''')
        self.frame(b'cpu:10:0\n')
        self.assertNotEqual(int((self.path / 'sampler-pid').read_text()), p.pid)
        p.send_signal(signal.SIGUSR1)
        self.frame(b'cpu:10:1\n')

    def test_network_history_is_complete_when_rendering_skips_samples(self):
        self.command('bc', 'exit 0\n')
        self.command('awk', 'exit 0\n')
        p = self.shell(modules.definitions('network') + '''
mod_init_vars
c_interval=1
c_history_size=5
c_ping_interval=0
c_monitor_ssid_enable=0
c_check_torrent_lock_file=''
mod_init_draw
counter=0
get_network_data() {
    local -n r=$1 t=$2
    counter=$((counter+1)); r=$((counter*10)); t=$((counter*20))
}
get_wireless_interface_and_signal() { return 0; }
read_sleep() { IFS= read -r -t .01 -u "$delay_fd" unused || :; }
exec {delay_fd}<> <(:)
render() {
    # Slow renderer forces coalescing, while history stays in the collector.
    IFS= read -r -t .06 -u "$delay_fd" unused || :
    printf 'history:%s:%s\\n' "${g_rx_history_values[*]}" "${g_metric_values[rx_60]}"
}
draw_fn=render
mod_loop
''')
        self.frame(b'history:10 10 10 10 10:10\n')
        p.send_signal(signal.SIGUSR1)
        self.assertIsNone(p.poll())

    def test_nvidia_selects_gpu_before_broker_coalesces_records(self):
        self.command('nvidia-smi', '''
[[ $1 == -i && $2 == 3 ]] || exit 13
printf '3, GPU, 10, 24.15, 100, 60, 40, 10, 50, 0, 0, 100, 200\\n'
exec sleep 30
''')
        p = self.shell(modules.definitions('nvidia') + '''
mod_init_vars
c_gpu_index=3
render() { printf 'gpu:%s:%s\\n' "${g_gpu_metrics_value[power.draw]:-none}" "$g_dzen2_show_short_metric"; }
draw_fn=render
mod_loop
''')
        self.frame(b'gpu:24:1\n')
        p.send_signal(signal.SIGUSR1)
        self.frame(b'gpu:24:0\n')

    def test_cava_failure_does_not_restart(self):
        self.command('pactl', 'exit 0\n')
        self.command('cava', "printf 'start\\n' >> \"$TMP_DIR/starts\"; exit 9\n")
        p = self.shell(modules.definitions('cava_out') + '''
MOD_NAME=MOD_CAVA
mod_init_vars
write_config() { : > "$1"; }
c_fn_create_file=write_config
MOD_CAVA_draw_frame_plain() { printf '%s\\n' "$1"; }
mod_loop
''')
        _, err = p.communicate(timeout=3)
        self.assertEqual(p.returncode, 1, err)
        self.assertEqual((self.path / 'starts').read_text(), 'start\n')

    def test_collector_exit_terminates_module_without_restart(self):
        p = self.shell('''source "$MODULE_CORE_DIR/functions"
mod_collect() { printf 'start\\n' >> "$TMP_DIR/starts"; return 17; }
mod_on_data() { :; }
mod_render() { :; }
mod_events
''')
        _, err = p.communicate(timeout=3)
        self.assertEqual(p.returncode, 1, err)
        self.assertEqual((self.path / 'starts').read_text(), 'start\n')
        self.assertIn(b'no restart', err)


if __name__ == '__main__':
    unittest.main()
