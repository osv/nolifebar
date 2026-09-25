#!/usr/bin/env python3
"""Run the real launcher against a fake backend and modules that crash or lack a dependency."""
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]


def alive(pid):
    try:
        stat = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
        return stat[0] != 'Z'
    except FileNotFoundError:
        return False


def eventually(predicate, timeout=6):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if predicate():
            return True
        time.sleep(.02)
    return False


class Launcher(unittest.TestCase):
    def test_crash_clears_without_restart_and_stops_children(self):
        self.exercise_failure('crash')

    def test_missing_dependency_stops_without_restart(self):
        self.exercise_failure('missing_dependency')

    def test_event_worker_failure_clears_without_restart(self):
        self.exercise_failure('event_worker')

    def exercise_failure(self, failure):
        with tempfile.TemporaryDirectory(prefix='nolifebar-launcher-') as tmp:
            path = Path(tmp)
            config = path / (path.name + '.rc')
            config.write_text('''CFG_MODULES=(probe healthy)
CFG_STATUS_BAR_CMD=("$AUDIT_DIR/backend")
MAIN_format_template() { printf '[{out_probe}|{out_healthy}]\\n'; }
''')
            module = path / 'mod_probe'
            module.write_text('''#!/usr/bin/env bash
printf '%s\\n' "$$" >> "$AUDIT_DIR/module-pids"
if [[ "$AUDIT_FAILURE" == missing_dependency ]]; then
    source "$MODULE_CORE_DIR/functions"
    com_util_check_dependencies "__nolifebar_missing_${AUDIT_DIR##*/}"
fi
if [[ "$AUDIT_FAILURE" == event_worker ]]; then
    source "$MODULE_CORE_DIR/functions"
    mod_collect() {
        printf '%s\\n' "$BASHPID" >> "$AUDIT_DIR/collector-pids"
        exec sleep 300
    }
    mod_render() {
        printf '%s\\n' "$BASHPID" > "$AUDIT_DIR/worker-pid"
        printf 'stale\\n'
    }
    com_event_run
fi
sleep 300 &
printf '%s\\n' "$!" >> "$AUDIT_DIR/collector-pids"
printf 'stale\\n' > "$FIFO_FILE"
printf 'interrupted-record' > "$FIFO_FILE"
wait
''')
            module.chmod(0o755)
            healthy = path / 'mod_healthy'
            healthy.write_text('''#!/usr/bin/env bash
printf '%s\\n' "$$" > "$AUDIT_DIR/healthy-pid"
printf 'alive\\n' > "$FIFO_FILE"
exec sleep 300
''')
            healthy.chmod(0o755)
            backend = path / 'backend'
            backend.write_text('''#!/usr/bin/env bash
printf '%s\\n' "$$" > "$AUDIT_DIR/backend-pid"
while IFS= read -r line; do
    printf '%s\\n' "$line" >> "$AUDIT_DIR/frames"
done
''')
            backend.chmod(0o755)
            frames = path / 'frames'
            log = path / 'log'
            env = dict(os.environ, AUDIT_DIR=str(path), AUDIT_FAILURE=failure)
            with log.open('w') as output:
                p = subprocess.Popen(['bash', str(ROOT / 'bin/nolifebar-start'), str(config)],
                                     env=env, stdout=output, stderr=output, start_new_session=True)
                try:
                    if failure in ('crash', 'event_worker'):
                        self.assertTrue(eventually(lambda: frames.exists() and '[stale|alive]\n' in frames.read_text()), log.read_text())
                        old_pid = int((path / 'module-pids').read_text().splitlines()[0])
                        if failure == 'event_worker':
                            os.kill(int((path / 'worker-pid').read_text()), signal.SIGKILL)
                        else:
                            os.kill(old_pid, signal.SIGUSR2)
                    else:
                        self.assertTrue(eventually(lambda: 'Missing executables:' in log.read_text()), log.read_text())
                    self.assertTrue(eventually(lambda: 'module stopped' in log.read_text()), log.read_text())
                    self.assertTrue(eventually(lambda: frames.exists() and frames.read_text().endswith('[|alive]\n')), log.read_text())
                    # Observe longer than the former first restart delay.
                    time.sleep(1.3)
                    pids = list(map(int, (path / 'module-pids').read_text().splitlines()))
                    self.assertEqual(len(pids), 1, log.read_text())
                    self.assertFalse(alive(pids[0]))
                    collectors = (list(map(int, (path / 'collector-pids').read_text().splitlines()))
                                  if (path / 'collector-pids').exists() else [])
                    self.assertTrue(eventually(lambda: not any(map(alive, collectors))))
                    healthy_pid = int((path / 'healthy-pid').read_text())
                    self.assertTrue(alive(healthy_pid))
                    self.assertIsNone(p.poll(), log.read_text())
                    p.terminate()
                    p.wait(timeout=6)
                    tracked = pids + collectors + [healthy_pid, int((path / 'backend-pid').read_text())]
                    self.assertTrue(eventually(lambda: not any(map(alive, tracked))), log.read_text())
                finally:
                    if p.poll() is None:
                        p.terminate()
                        p.wait(timeout=6)
                    for name in ('module-pids', 'collector-pids', 'backend-pid', 'healthy-pid'):
                        if (path / name).exists():
                            for pid in map(int, (path / name).read_text().splitlines()):
                                if alive(pid):
                                    os.kill(pid, signal.SIGKILL)
                    runtime = Path('/tmp') / ('nolifebar--' + config.name)
                    if runtime.exists():
                        for file in runtime.iterdir():
                            file.unlink()
                        runtime.rmdir()


if __name__ == '__main__':
    unittest.main()
