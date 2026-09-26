"""Shared FIFO/process fixture for broker and module integration tests."""
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / 'lib/nolifebar'
BROKER = os.environ.get('MODULE_BROKER_BIN', str(ROOT / 'bin/nolifebar-module-broker'))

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
                        CFG_BACKEND='plain', PATH=str(Path(BROKER).resolve().parent) + ':' + str(ROOT / 'bin') + ':' + os.environ['PATH'])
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
