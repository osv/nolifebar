#!/usr/bin/env python3
"""NVIDIA CSV-to-dzen2 integration; only nvidia-smi is stubbed, no GPU/X11 needed."""
from pathlib import Path
import signal
import unittest

from module_fixture import BROKER, Fixture, until


class NvidiaTests(Fixture):
    def test_nvidia_csv_to_real_dzen2_renderer_through_worker_and_broker(self):
        self.env.update(LC_ALL='C.utf8', LANGUAGE='uk:ru')
        # Only the hardware boundary is stubbed. Launch the actual module,
        # including com_module_run/backend selection, callbacks and drawing helpers.
        self.env.update(CFG_BACKEND='dzen2', CFG_HEIGHT='24', MOD_NAME='MOD_NVIDIA')
        (self.path / 'config').write_text('''CFG_DEFAULT_DRAW_FLAG_PARAMS=()
MOD_NVIDIA_init_vars() {
    c_gpu_index=3
    c_interval=7
    # Expose the two parsed fields absent from the default long view as well.
    c_visible_metrics_long+=(name memory.total)
}
''')
        self.command('nvidia-smi', r'''
[[ $LC_ALL == C ]] || exit 16
[[ $# == 6 && $1 == -i && $2 == 3 && $3 == -l && $4 == 7 ]] || exit 13
[[ $5 == --query-gpu=index,name,fan.speed,power.draw,memory.total,memory.free,memory.used,utilization.gpu,temperature.gpu,utilization.decoder,utilization.encoder,clocks.current.graphics,clocks.current.memory ]] || exit 14
[[ $6 == --format=csv,noheader,nounits ]] || exit 15
printf '%s\n' "$BASHPID" > "$TMP_DIR/nvidia-source-pid"
exec cat
''')
        p = self.shell('exec bash "$MODULE_CORE_DIR/mod_nvidia"')
        click_prefix = f'^ca(1, kill -SIGUSR1 {p.pid})^ca(3, kill -SIGUSR2 {p.pid})'

        def receive():
            until(lambda: b'\n' in self.output_bytes())
            frame, self.bytes = self.bytes, b''
            self.assertEqual(frame.count(b'\n'), 1, 'expected one complete frame')
            frame = frame.decode()
            self.assertTrue(frame.startswith(click_prefix), frame)
            self.assertTrue(frame.endswith('^ca()^ca()\n'), frame)
            return frame

        def sample(csv):
            p.stdin.write((csv + '\n').encode())
            p.stdin.flush()
            return receive()

        def assert_metrics(frame, metrics):
            for metric in metrics:
                with self.subTest(metric=metric):
                    self.assertIn('^ba(57,_LEFT)' + metric, frame)

        receive()  # Initial placeholder frame, before any hardware data.
        source_pid = int(until(lambda: (self.path / 'nvidia-source-pid').read_text()
                               if (self.path / 'nvidia-source-pid').exists() else None))
        children_file = Path(f'/proc/{p.pid}/task/{p.pid}/children')
        children = set(map(int, children_file.read_text().split()))
        self.assertEqual(Path(f'/proc/{p.pid}/exe').resolve(), Path(BROKER).resolve())
        self.assertIn(source_pid, children)
        self.assertEqual(len(children), 2)  # Persistent source and Bash worker.
        worker_pid, = children - {source_pid}
        self.assertEqual(Path(f'/proc/{worker_pid}/comm').read_text().strip(), 'bash')

        first = sample(r'3, NVIDIA Тест\GPU, 11, 24.15, 8192, 6000, 2192, 71, 69, 2, 0, 1500, 900')
        assert_metrics(first, ('Pwr  24W', 'GPU  71%', 'Dec   2%', 'Enc   0%'))
        self.assertNotIn('24.15', first)
        self.assertNotIn('Fre ', first)
        # Power is below its threshold: outlined top-row flag.
        self.assertIn('^ro(60x11)^p(-57;0)^ba(57,_LEFT)Pwr  24W', first)
        self.assertIn('^r(60x10-0+10)^fg(<WIDGET_FLAG_BG>)^p(-57;0)^ba(57,_LEFT)GPU  71%', first)

        # No new CSV: the real action handler redraws the cached state.
        p.send_signal(signal.SIGUSR1)
        long_frame = receive()
        assert_metrics(long_frame, ('Fre 6000M', 'Use 2192M', 'Fan  11%', 't    69°C',
                                    'Pwr  24W', 'GPU  71%', 'M  900MHz', 'P 1500MHz',
                                    'Dec   2%', 'Enc   0%', r'NVIDIA Тест\GPU', 'Ttl 8192M'))
        p.send_signal(signal.SIGUSR1)
        self.assertEqual(receive(), first)

        second = sample('3, NVIDIA Другий, 0, 31.99, 16384, 1024, 15360, 10, 80, 0, 3, 900, 1500')
        assert_metrics(second, ('Pwr  31W', 'GPU  10%', 'Dec   0%', 'Enc   3%'))
        self.assertNotIn('Pwr  24W', second)
        # The new sample crosses the power threshold: filled top-row flag.
        self.assertIn('^r(60x11)^fg(<WIDGET_FLAG_BG>)^p(-57;0)^ba(57,_LEFT)Pwr  31W', second)
        self.assertIn('^ro(60x10-0+10)^p(-57;0)^ba(57,_LEFT)GPU  10%', second)
        p.send_signal(signal.SIGUSR1)
        assert_metrics(receive(), ('Fre 1024M', 'Use 15360M', 'Fan   0%', 't    80°C',
                                   'Pwr  31W', 'GPU  10%', 'M 1500MHz', 'P  900MHz',
                                   'Dec   0%', 'Enc   3%', 'NVIDIA Другий', 'Ttl 16384M'))
        self.assertEqual(set(map(int, children_file.read_text().split())), children)

        p.stdin.close()
        p.stdin = None
        stdout, stderr = p.communicate(timeout=3)
        self.assertEqual(stdout, b'')  # Frames go through the broker's FIFO.
        self.assertEqual(p.returncode, 1, stderr)
        self.assertIn(b'no restart', stderr)
        for pid in children:
            self.assertFalse(Path(f'/proc/{pid}').exists(), f'child {pid} leaked')


if __name__ == '__main__':
    unittest.main()
