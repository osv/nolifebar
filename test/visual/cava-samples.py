#!/usr/bin/env python3
"""Print one synthetic replay file, e.g. cava-samples.py cava_out > cava_out.lemonbar.bash."""

import argparse
import array
import math
import os
from pathlib import Path
import random
import select
import subprocess
import tempfile
import time

RATE = 44100


def synth(kind):
    """Five seconds of signed 16-bit stereo PCM for CAVA's fifo input."""
    R = RATE
    random.seed(7)
    N = R * 5
    T = 2 * math.pi
    out = [0.0] * N
    if kind == "music":

        def tone(f, start, dur, amp, harm, dec):
            a = int(start * R)
            for i in range(a, min(N, a + int(dur * R))):
                t = (i - a) / R
                e = min(1, t / 0.005) * math.exp(-t * dec)
                out[i] += (
                    amp
                    * e
                    * sum(
                        math.sin(T * f * h * t + h) / h**1.1
                        for h in range(1, harm + 1)
                        if f * h < 16000
                    )
                )

        beat = 0.5
        for b in range(10):
            s = b * beat
            a = int(s * R)
            for i in range(a, min(N, a + int(0.25 * R))):
                t = (i - a) / R
                out[i] += (
                    0.55
                    * math.exp(-t * 14)
                    * math.sin(T * (48 * t + 3.2 * (1 - math.exp(-t * 30))))
                )
            root = [55, 55, 43.65, 49][b // 2 % 4]
            tone(root, s, 0.45, 0.26, 8, 3)
            tone(root * 2, s + 0.25, 0.25, 0.16, 6, 5)
            if b % 2 == 0:
                for m in (4, 4.757, 5.993, 8):
                    tone(root * m, s, 1, 0.06, 14, 1.5)
            tone(root * 8 * [1, 1.189, 1.498, 1.782][b % 4], s, 0.5, 0.09, 16, 3)
            if b % 2:
                for i in range(a, min(N, a + int(0.18 * R))):
                    out[i] += 0.16 * math.exp(-(i - a) / R * 22) * random.uniform(-1, 1)
            for o in (0, 0.25):
                h = int((s + o) * R)
                p = 0
                for i in range(h, min(N, h + int(0.08 * R))):
                    x = random.uniform(-1, 1)
                    out[i] += 0.09 * math.exp(-(i - h) / R * 45) * (x - p)
                    p = x
    else:
        # Syllables: harmonics of a moving pitch shaped by vowel formants, plus breath and room noise.
        V = [(700, 1200, 2500), (400, 2000, 2600), (500, 900, 2450), (300, 2250, 3000)]
        ph = 0
        b = 0
        for i in range(N):
            t = i / R
            syl = t / 0.24
            k = int(syl)
            x = syl - k
            e = math.sin(math.pi * x) ** 0.7 if k % 6 != 5 else 0
            f0 = 125 + 18 * math.sin(t * 2.1) + 10 * x
            ph += T * f0 / R
            F = V[k % 4]
            b = 0.97 * b + 0.03 * random.uniform(-1, 1)
            s = 0
            if e:
                for h in range(1, 40):
                    f = h * f0
                    g = sum(
                        a / (1 + ((f - c) / w) ** 2)
                        for c, w, a in zip(F, (90, 130, 200), (1, 0.5, 0.25))
                    )
                    s += (g + 0.05 / h) * math.sin(h * ph)
            out[i] = 0.12 * e * s + 0.02 * b + 0.001 * random.uniform(-1, 1)
    m = max(map(abs, out))
    lvl = 0.8 if kind == "music" else 0.14
    a = array.array("h")
    for v in out:
        a += array.array("h", [int(v / m * lvl * 32767)] * 2)
    return a.tobytes()


def sample(module):
    # Match mod_cava_{in,out} and cfg-lemonbar.rc, except for the PCM source.
    if module == "cava_out":
        kind, bars, fps, noise, extra = "music", 12, 30, 20, ""
    else:
        kind, bars, fps, noise, extra = (
            "speech",
            6,
            20,
            15,
            "autosens=0\nsensitivity=4400",
        )
    audio = synth(kind)
    with tempfile.TemporaryDirectory() as tmp:
        fifo = Path(tmp) / "audio"
        os.mkfifo(fifo)
        config = Path(tmp) / "cava.cfg"
        config.write_text(f"""[general]
bars={bars}
framerate={fps}
{extra}
[input]
method=fifo
source={fifo}
sample_rate={RATE}
[output]
method=raw
raw_target=/dev/stdout
data_format=ascii
ascii_max_range=7
channels=mono
mono_option=average
[smoothing]
noise_reduction={noise}
""")
        output = Path(tmp) / "frames"
        with output.open("wb") as frames, fifo.open("r+b", buffering=0) as stream:
            with subprocess.Popen(
                ["cava", "-p", config],
                stdout=frames,
                env={**os.environ, "LC_ALL": "C", "XDG_CONFIG_HOME": tmp},
            ) as cava:
                try:
                    chunk = RATE * 4 // 100  # 10 ms of stereo samples
                    start = time.monotonic()
                    for n, offset in enumerate(range(0, len(audio), chunk)):
                        if (
                            cava.poll() is not None
                            or not select.select([], [stream], [], 1)[1]
                        ):
                            raise RuntimeError("cava stopped reading its fifo")
                        stream.write(audio[offset : offset + chunk])
                        time.sleep(max(0, start + (n + 1) / 100 - time.monotonic()))
                finally:
                    cava.terminate()
                    try:
                        cava.wait(timeout=2)
                    except subprocess.TimeoutExpired:
                        cava.kill()
        # Scheduling varies. Keep a frame with a wide range of levels after warm-up.
        lines = output.read_text().splitlines()[fps:]
        valid = [
            line
            for line in lines
            if len(line) == bars * 2
            and line[1::2] == ";" * bars
            and all(x in "01234567" for x in line[::2])
        ]
        if not valid:
            raise RuntimeError("no complete cava frame")
        if module == "cava_out":
            # Prefer a bass peak between hi-hat hits. Keep the actual FFT
            # levels together, including the quieter treble bands.
            music = []
            for line in valid:
                levels = list(map(int, line[::2]))
                if (
                    max(levels[:3]) > max(levels[3:])
                    and max(levels[3:7]) >= max(levels[-4:]) + 3
                ):
                    music.append(line)
            if not music:
                raise RuntimeError("no bass-led cava frame, try again")
            valid = music
        frame = max(valid, key=lambda line: (len(set(line)), sum(map(int, line[::2]))))
        print(
            f"# synthetic: CAVA fifo output for generated {kind} ({bars} bars, 0 to 7)"
        )
        print(f"sample_line='{frame}'")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("module", choices=["cava_in", "cava_out"])
    sample(parser.parse_args().module)
