#!/usr/bin/env python3
"""Exercise real FIFO framing, clearing, per-update writers and output bounds."""
import os
from pathlib import Path
import select
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
BINARY = os.environ.get('MULTIPLEXER_BIN', str(ROOT / 'bin/nolifebar-multiplexer'))


class Multiplexer(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='nolifebar-mux-')
        self.path = Path(self.tmp.name)
        self.inputs = [self.path / n for n in ('template', 'out_a', 'out_b')]
        for path in self.inputs:
            os.mkfifo(path)
        self.error = tempfile.TemporaryFile()
        self.proc = subprocess.Popen([BINARY, *map(str, self.inputs)],
                                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                     stderr=self.error)
        self.fds = [os.open(path, os.O_RDWR) for path in self.inputs]
        self.buffer = b''
        self.write(0, b'[{out_a}|{out_b}]\n')
        self.until(b'[|]')

    def tearDown(self):
        self.proc.terminate()
        self.proc.communicate(timeout=3)
        for fd in self.fds:
            if fd >= 0:
                os.close(fd)
        self.error.close()
        self.tmp.cleanup()

    def write(self, index, data):
        while data:
            data = data[os.write(self.fds[index], data):]

    def line(self, timeout=2):
        end = time.monotonic() + timeout
        while b'\n' not in self.buffer:
            remaining = end - time.monotonic()
            if remaining <= 0 or not select.select([self.proc.stdout], [], [], remaining)[0]:
                return None
            chunk = os.read(self.proc.stdout.fileno(), 131072)
            self.assertTrue(chunk, 'multiplexer unexpectedly exited')
            self.buffer += chunk
        line, self.buffer = self.buffer.split(b'\n', 1)
        return line

    def until(self, expected):
        end = time.monotonic() + 3
        while time.monotonic() < end:
            line = self.line()
            if line == expected:
                return
            self.assertIsNotNone(line, f'missing frame {expected[:100]!r}')
        self.fail(f'missing frame {expected[:100]!r}')

    def test_partial_lines_are_not_published(self):
        self.write(1, b'hel')
        self.assertIsNone(self.line(.08))
        self.write(2, b'B\n')
        self.until(b'[|B]')
        self.write(1, b'lo\n')
        self.until(b'[hello|B]')

    def test_clear_and_multiple_records(self):
        self.write(1, b'old\n')
        self.until(b'[old|]')
        self.write(1, b'one\ntwo\n')
        self.until(b'[two|]')
        self.write(1, b'\n')
        self.until(b'[|]')

    def test_writer_closes_between_updates_without_restarting_module(self):
        self.write(1, b'first\n')
        self.until(b'[first|]')
        os.close(self.fds[1])
        self.fds[1] = -1
        # No external writer remains during this gap; the module is still alive.
        self.assertIsNone(self.line(.08))
        self.fds[1] = os.open(self.inputs[1], os.O_WRONLY)
        self.write(1, b'second\n')
        self.until(b'[second|]')
        self.assertIsNone(self.line(.08))

    def test_large_fragmented_line_and_overflow_recovery(self):
        self.write(1, b'x' * 20000)
        self.assertIsNone(self.line(.08))
        self.write(1, b'y' * 20000 + b'\n')
        self.until(b'[' + b'x' * 20000 + b'y' * 20000 + b'|]')
        self.write(1, b'z' * 70000 + b'\nrecovered\n')
        self.until(b'[recovered|]')
        self.error.seek(0)
        self.assertIn(b'oversized line discarded', self.error.read())

    def test_composed_output_and_placeholder_bounds(self):
        self.write(1, b'x' * 40000 + b'\n')
        self.until(b'[' + b'x' * 40000 + b'|]')
        self.write(0, b'{out_a}{out_a}\n')
        self.assertIsNone(self.line(.08))
        self.write(0, b'{' + b'x' * 300 + b'}\n')
        self.assertIsNone(self.line(.08))
        self.write(0, b'{unterminated\n')
        self.assertIsNone(self.line(.08))
        self.write(0, b'ok\n')
        self.until(b'ok')
        self.assertIsNone(self.proc.poll())

    def test_regular_files_initialize_and_update(self):
        template = self.path / 'file-template'
        value = self.path / 'file-value'
        template.write_text('<{file-value}>\n')
        value.write_text('initial\n')
        p = subprocess.Popen([BINARY, str(template), str(value)],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, bufsize=0)
        try:
            self.assertTrue(select.select([p.stdout], [], [], 2)[0])
            self.assertEqual(p.stdout.readline(), b'<initial>\n')
            value.write_text('updated\n')
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                self.assertTrue(select.select([p.stdout], [], [], 2)[0])
                if p.stdout.readline() == b'<updated>\n':
                    break
            else:
                self.fail('file update not rendered')
        finally:
            p.terminate()
            p.communicate(timeout=3)


if __name__ == '__main__':
    unittest.main()
