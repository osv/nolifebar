# Tests

`make test` (also `make check`) builds a test-only C helper and runs the Bash
suites. No Python, pip, GPU, audio server or X11 session is needed. The Linux
integration tests use `/proc`, FIFO pipe sizing and util-linux `setsid`.

The helper is a `check_PROGRAMS` target: normal builds and installs do not ship
it. `make test-06-module-broker` builds it automatically. To select one scenario:

```bash
TEST_FILTER=partial_input make test-06-module-broker
```

Each `test_*` function runs in a fresh subshell with its own temporary directory,
config, mock-command directory and helper. The runner prints the suite filename,
status and scenario name, and continues after failures. Statuses are green `OK`,
yellow `SKIP` and red `FAIL`; `NO_COLOR=1` disables colors. A scenario can call
`skip` to exit with the conventional skip status 77. Failed commands stop that scenario immediately;
stderr and the launched scripts are printed on failure. The helper terminates
and reaps test processes on success and failure, including orphaned descendants.
Modules must still clean up their own children: assertions check this **before**
the helper's final cleanup.

## Writing a scenario

```bash
test_partial_record_survives_click() {
    start_cached_module  # Suite-specific fixture; initial frame already checked.
    input part
    message view
    expect_frame "initial:1:$pid"$'\n'
    input $'ial\n'
    expect_frame "partial:1:$pid"$'\n'
    alive
}
```

Prefer explicit actions and expectations to a scenario DSL. Repeated setup
belongs in a named Bash function; parameter tables belong in the test when they
make the cases easier to compare. Module scripts and mock commands use quoted
heredocs so `$BASHPID`, `$$` and module variables expand in the tested process.
Use an unquoted heredoc only when intentionally substituting test parameters.

| Operation | Meaning |
| --- | --- |
| `stub command <<'SCRIPT'` | Replace a hardware/external command in the fixture PATH |
| `start_shell <<'SCRIPT'` | Start a script; expose `$proc` and the real `$pid` |
| `start_module name <<'SCRIPT'` | Load the real module definitions, then run the supplied script |
| `run_module name <<'SCRIPT'` | Run to successful exit; capture `$output` and `$diagnostics` |
| `input "$data"` / `source_send "$data"` | Write to module stdin / raw broker source |
| `send channel "$data"` / `send_nul channel "$data"` | Send exact bytes / append a NUL delimiter |
| `message text` | Send a click or script message to the fixture module (`in_test`) |
| `signal TERM [pid]` | Signal the current process or an explicit child |
| `expect_frame "$frame"` | Read until the exact newline-terminated frame; append to `$frames` |
| `expect_line channel "$line" [ms]` | Check the next complete line, preserving newlines |
| `expect_event "$event"` / `respond "$frame"` | Read broker length-prefixed events / send NUL-delimited replies |
| `expect_quiet channel [ms]` | Assert no readable bytes or EOF arrive during the interval |
| `expect_exit status [process] [ms]` | Wait and verify exit code (signals use 128 + signal) |
| `expect_file path "$text"` / `expect_file_eq` | Wait for file contents to contain / equal the value |
| `assert_eq`, `assert_has`, `assert_lacks`, `assert_absent`, `assert_fails` | Synchronous assertions |
| `repeat char count variable` | Build a long test payload without external tools |

Channels are named `output` (fixture FIFO) and `$proc.in`, `$proc.out`,
`$proc.err`, `$proc.source`. `open_fifo` and `close_channel` manage additional
channels; `pipe_size output 4096` creates real backpressure. `drain channel`
returns currently available bytes in `$reply` without waiting. Reading never
happens implicitly: a slow-consumer test keeps the FIFO full until its explicit
read. Test payloads are capped at 8 MiB; operations have bounded deadlines.

Bash variables cannot contain NUL. Use `send_nul` to produce binary delimiters;
the C helper also parses event lengths in bytes. The tested protocol rejects NUL
inside line records. Text replies and frames preserve trailing newlines and UTF-8.

## Panel screenshots

```bash
make test-visual                             # both programs, including clicks
make test-visual SCENARIOS="lemonbar-alert"  # one picture
make test-visual SCENARIOS=lemonbar          # all lemonbar scenarios
make test-visual SCENARIOS=alert             # alert for both programs
make test-visual SCENARIOS=lemonbar-clicks   # real clicks and a two-frame burst
make test-visual-update                      # replace pictures, skip clicks
nix flake check                              # run the checks in a sandbox
```

Pictures are named `<program>-<scenario>`, for example
`test/visual/expected/lemonbar-alert.png`. Overlapping selections run once.
With `VISUAL_CONFIG`, name the program explicitly so only that program uses
your config, e.g. `VISUAL_CONFIG=custom.rc make test-visual SCENARIOS=lemonbar`.

The pictures in the top README, `docs/images/`, are the `normal` and `alert`
ones cut into rows between blocks (`test/visual/readme-images.bash`). Updating
a scenario regenerates its image; a check fails when the two do not match.

`test/visual/panel.rc` sources `cfg-top-bar.rc` or `cfg-lemonbar.rc` and uses
`MOD_<NAME>_init_draw` hooks to replace `mod_collect` with recorded data.
The real renderers, broker, multiplexer, replacer and dzen2 or lemonbar run
on a private Xvfb. The clock shows 12:34. Collector tests belong to
`03-modules` and `06-module-broker`.

A screenshot fails on any different pixel, an error in the panel log or a module
without data. It leaves `actual`, `expected`, `diff` pictures and the log in
`test/visual/out/`. Nix pins fonts and tools, which is why these tests are not
part of `make test`. Expected pictures are verified on x86_64 only.

| Scenario | Data |
| --- | --- |
| `normal` | `data/normal/` |
| `alert` | `data/alert/`, falling back to `data/normal/` for other modules |
| `hints` | `data/hints/`: xmonad key hints in their own window over the bar |
| `no-data` | none: collectors stay silent, as before the first sample |

New directories in `test/visual/data/` are discovered automatically. Put only
the changed modules there. In each directory, `<module>.<program>.bash` takes
precedence over `<module>.bash` before falling back to `data/normal/`.

`lemonbar-clicks` uses four normal samples and has no expected PNG. It checks
that the second of two frames sent together reaches the screen, then uses
xdotool to click the keyboard, first workspace and CAVA output and scroll
over volume. Stubs record the external commands. The CAVA collector checks
for a pause request and the picture must stay unchanged.

### Recording data

```bash
make snapshot-record                                  # only modules without data
make snapshot-record MODULES="network disk_io"        # replace these
make snapshot-record MODULES=network DURATION=300     # wait longer, e.g. for traffic
```

This runs the real collectors on your machine for `DURATION` seconds (90 by
default) and keeps the last sample of each module. Network and disk samples carry
the history of the last 80 seconds, so a longer run gives time for activity but
not a longer graph. Your running panel is not affected.

Modules without a collector (`time`, `ua_alerts`) need no data. Files marked
`# synthetic` on the first line, such as `nvidia`, are handwritten and replaced
only with `FORCE=1`. The data is plain Bash, so rare states can be edited in:

```bash
sample_vars=(g_battery_info)      # snapshot modules: arrays and their contents
declare -A g_battery_info=(
    ['capacity']='5'
    ...
)
sample_line='Volume: 55 Muted: no Sink: test-sink'    # line modules
```

The window title, Wi-Fi name and audio sink are replaced while recording
(`visual_sanitize` in `panel.rc`). Review the files before committing.

To regenerate the lemonbar spectra, run this in `nix develop`, or with Python 3
and `cava` on PATH. A failed run keeps the old file. The
script feeds synthetic audio through a FIFO and selects a frame after warm-up.
Review the new samples before updating the pictures and the literal glyph
checks in `test/08-lemonbar.spec.bash`.

```bash
for name in cava_out cava_in; do
    file=test/visual/data/normal/$name.lemonbar.bash
    python3 test/visual/cava-samples.py $name > $file.new && mv $file.new $file || rm -f $file.new
done
```

## Coverage retained from the Python suites

The five migrated suites keep all 72 original scenario names: 26 module tests,
6 multiplexer tests, 3 launcher tests, 36 broker/integration tests and 1 complete
NVIDIA rendering test. Their parameter loops still cover popup policies, every
shipped module, CAVA frame/legacy renderers, source-control modes, repeated
samples, snapshot boundaries and 500 update/click cycles. The existing functions
and replacer suites share the same runner; unit cases are grouped by function.

## Optional performance measurements

```bash
make test/io-helper
bash test/perf-module-broker.bash --root /path/to/built/checkout
bash test/perf-module-broker.bash --root /path/to/built/checkout --snapshot
```

`bash test/perf-memory.bash CONFIG [CHECKOUT]` reports the memory of the Bash
processes of every module, as the median of `RUNS=3` panels measured `SETTLE=20`
seconds after the start. It needs Xvfb. Name modules without their programs in
`SKIP`, for example `SKIP=nvidia`.

The transport benchmark requires `strace` and ptrace permission, reports unavailable
tracing explicitly and does not run in the ordinary CI suite. It retains the
repeat/change/burst/slow-consumer workloads, process/FD counts, syscall totals
and ten click-latency measurements. The driver now uses Bash/C, so compare both
checkouts with this same driver; timing and coalescing can differ from historical
Python-driver measurements. Initialization and shutdown are outside the measured
interval.
