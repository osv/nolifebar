#!/usr/bin/env python3
"""Reproducible synthetic transport benchmark; source acquisition excluded.
Run with --root pointing to a built checkout. strace requires ptrace permission.
"""
import argparse
import collections
import fcntl
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--root', type=Path, default=Path(__file__).resolve().parents[1])
parser.add_argument('--samples', type=int, default=100)
parser.add_argument('--snapshot', action='store_true', help='include structured snapshot encoding/decoding')
args = parser.parse_args()
if args.samples <= 0:
    parser.error('--samples must be positive')
root = args.root.resolve()
try:
    probe = subprocess.run(['strace', '-o', '/dev/null', 'true'], capture_output=True)
except FileNotFoundError:
    raise SystemExit('strace unavailable; no syscall measurements')
if probe.returncode:
    raise SystemExit('ptrace unavailable; no syscall measurements: ' + probe.stderr.decode())
with tempfile.TemporaryDirectory(prefix='module-perf-') as tmp:
    tmp = Path(tmp)
    fifo = tmp / 'fifo'
    os.mkfifo(fifo)
    fd = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
    fcntl.fcntl(fd, fcntl.F_SETPIPE_SZ, 4096)
    trace = tmp / 'trace'
    env = dict(os.environ, MODULE_CORE_DIR=str(root / 'lib/nolifebar'),
               FIFO_FILE=str(fifo), TMP_DIR=str(tmp), PATH=str(root / 'bin') + ':' + os.environ['PATH'])
    code = '''source "$MODULE_CORE_DIR/functions"
printf '%s' "$$" > "$TMP_DIR/pid"
sample=initial; clicks=0
mod_collect() { exec cat; }
mod_on_data() { sample=$1; }
mod_on_action() { clicks=$((clicks+1)); }
mod_render() { printf '%s:%s\\n' "$sample" "$clicks"; }
com_event_run
'''
    if args.snapshot:
        code = code.replace('mod_collect() { exec cat; }',
            'declare -A values=([sample]=initial)\nmod_collect() { while IFS= read -r line; do values[sample]=$line; com_snapshot_emit values; done; }')
        code = code.replace('mod_on_data() { sample=$1; }',
            'mod_on_data() { com_snapshot_read "$1" values || return 1; sample=${values[sample]}; }')
        code = code.replace('com_event_run\n', 'com_event_run 0 snapshot\n')
    p = subprocess.Popen(['strace', '-f', '-ttt', '-o', str(trace), '-e',
        'trace=process,openat,pipe,pipe2,dup,dup2,dup3,fcntl,close,unlink', 'bash', '-c', code],
        env=env, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    def drain(timeout=.02):
        data = b''
        if select.select([fd], [], [], timeout)[0]:
            while True:
                try: data += os.read(fd, 65536)
                except BlockingIOError: break
        return data
    try:
        deadline = time.monotonic()+5
        while b'initial' not in drain():
            if p.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError('benchmark startup failed')
        pid = int((tmp / 'pid').read_text())
        def resources():
            ids = [pid]
            for parent in ids:
                ids.extend(map(int, Path(f'/proc/{parent}/task/{parent}/children').read_text().split()))
            return {'processes':len(ids), 'fds':sum(len(list(Path(f'/proc/{i}/fd').iterdir())) for i in ids)}
        before = resources()
        started = time.time()
        time.sleep(.1)  # idle
        for scenario in ('repeat', 'change', 'burst', 'slow'):
            for i in range(args.samples):
                value = 'same' if scenario == 'repeat' else f'{scenario}-{i}'
                if scenario == 'slow': value += ':' + 'x' * 6000
                p.stdin.write((value+'\n').encode()); p.stdin.flush()
                if scenario in ('repeat', 'change'): drain(.002)
            if scenario == 'slow': time.sleep(.1)
            drain()
        quiet_deadline = time.monotonic()+3
        while drain(.05):
            if time.monotonic()>quiet_deadline: raise RuntimeError('output did not settle')
        latency = []
        for i in range(10):
            tick = time.monotonic()
            os.kill(pid, signal.SIGUSR1)
            deadline = tick+3
            response = b''
            expected = f':{i+1}\n'.encode()
            while not response.endswith(expected):
                response += drain(.005)
                if time.monotonic()>deadline: raise RuntimeError('click timed out')
            latency.append((time.monotonic()-tick)*1000)
        ended = time.time()
        after = resources()
    finally:
        if (tmp/'pid').exists(): os.kill(int((tmp/'pid').read_text()), signal.SIGTERM)
        p.communicate(timeout=5)
        os.close(fd)
    counts = collections.Counter()
    for line in trace.read_text().splitlines():
        fields = line.split()
        if len(fields)>2:
            try: stamp=float(fields[1])
            except ValueError: continue
            if started <= stamp <= ended and '(' in fields[2]: counts[fields[2].split('(')[0]] += 1
    for name in ('clone', 'clone3', 'fork', 'vfork', 'execve', 'openat', 'pipe', 'pipe2', 'dup', 'dup2', 'dup3', 'fcntl', 'close', 'unlink'):
        counts.setdefault(name, 0)
    print(json.dumps({'snapshot': args.snapshot, 'samples_per_scenario': args.samples, 'resources_before':before,
        'resources_after':after, 'click_ms_max':max(latency), 'steady_syscalls':dict(counts)}, indent=2))
