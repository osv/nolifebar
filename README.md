A Unix way and easy-to-use tool for generating status bars.

![Build Status](https://github.com/osv/nolifebar/actions/workflows/build-and-test.yml/badge.svg)
![GitHub License](https://img.shields.io/github/license/osv/nolifebar)

The panels below are cut into rows to stay readable; click a picture to see the
whole 2560 px strip.

### dzen2: [`cfg-top-bar.rc`](lib/nolifebar/cfg-top-bar.rc)

[![dzen2 panel: workspaces, layout, window title, network, CPU, memory, GPU, disk, volume, audio spectra, clock, battery and keyboard](docs/images/dzen2-normal.png)](test/visual/expected/dzen2-normal.png)

With values over their limits:

[![dzen2 panel with alerts: urgent workspace, high memory and GPU load, muted volume, low battery and Caps Lock](docs/images/dzen2-alert.png)](test/visual/expected/dzen2-alert.png)

### lemonbar: [`cfg-lemonbar.rc`](lib/nolifebar/cfg-lemonbar.rc)

[![lemonbar panel: workspaces, layout, window title, network, CPU, memory, GPU, disk, volume, audio spectra, battery, keyboard and clock](docs/images/lemonbar-normal.png)](test/visual/expected/lemonbar-normal.png)

With values over their limits:

[![lemonbar panel with alerts: urgent workspace, high memory, swap and GPU load, muted volume, low battery and Caps Lock in red](docs/images/lemonbar-alert.png)](test/visual/expected/lemonbar-alert.png)

# BUILD

    autoreconf --install
    ./configure
    make

| Needed for | Programs |
| --- | --- |
| Build and `make test` | C compiler, make, autotools, pkg-config, `awk`, `setsid`; X11, Xft, XCB (EWMH, ICCCM) and PulseAudio libraries |
| Panel | `setsid`, dzen2 or lemonbar; popups always use dzen2 |
| Modules | see the table in [Lemonbar panel](#lemonbar-panel); a module that misses a program stops |
| Screenshot tests | Nix only |
| Benchmarks and CAVA test data | Xvfb, `strace`, Python 3; included in `nix develop` |

`configure` warns when no panel program or `setsid` is found, and still builds.

# INSTALL

    autoreconf --install
    ./configure --prefix=/usr/local
    make
    sudo make install

The launcher requires `setsid` (util-linux) to manage module processes.
When a module exits, its value is cleared and
its child processes are stopped. Failed modules are logged and are not restarted
automatically, including when required executables are missing. Other modules
continue running.

Run `make test` to check the shared functions, replacement engine, modules,
FIFO transport and launcher. `make check` runs the same suite. Tests use Bash and
a test-only C helper, mock collectors and a mock backend; they do not require
Python or an X11 session. See [test conventions](test/README.md).

# Lemonbar panel

From the checkout, run one of:

```bash
nix run .#nolifebar-start -- lib/nolifebar/cfg-lemonbar.rc
bin/nolifebar-start lib/nolifebar/cfg-lemonbar.rc    # after make, without Nix
```

Use an X11 session with Terminus, Noto Sans and Noto Color Emoji. The flake's
`packageWithOptions` enables `useLemonbar` by default, adding coreutils and
our patched lemonbar-xft to the launcher's PATH. Set `options.useLemonbar = false;`
to omit those dependencies. Unpatched lemonbar-xft shows boxes for emoji above
U+FFFF even with the fallback font installed.

Without Nix, put these programs on `PATH` in addition to the built
`nolifebar-*` binaries. A module that finds one of its programs missing stops,
and the log names it in `Missing executables`.

| Needed for | Programs |
| --- | --- |
| Launcher and panel | `bash`, `setsid`, `stdbuf`, lemonbar with Xft |
| Workspace and keyboard clicks | `xdotool`, `xkb-switch` |
| Volume | `pactl` |
| Audio spectra | `cava`; `pactl` for the input spectrum |
| Network | `ping`, `iwgetid`, `iwevent`; `awk` for the dzen2 chart |
| Disk | `awk` |
| CPU | `ps` and `awk` for its popup; `lscpu` to group cores by type on dzen2 |
| XMonad layout | `xprop`; `xmonadctl` for its clicks |
| NVIDIA GPU | `nvidia-smi`; `sed` for its popup |
| OpenVPN, off by default | `systemctl`, `journalctl` |
| UA alerts popup, off by default | `curl`, ImageMagick (`convert`) |
| Popups | `dzen2`, `xdotool` |

The panel uses Terminus at size 12 and truncates live window titles to 35
characters including the ellipsis. Network rates appear as `12↓ 12↑` followed
by latency. CPU, memory and swap turn red at 90% in the default theme.

The selected workspace is drawn on a coloured background. Other workspaces with
windows use the normal text colour, and empty ones are hidden. The panel shows
at most 15 workspaces besides the selected one.

| Block | Left click | Wheel up / down | Right click |
| --- | --- | --- | --- |
| Workspace | Switch to it | Previous / next desktop | |
| XMonad layout (with `xmonadctl`) | Default layout | Next / previous layout | |
| Keyboard | Next layout | | |
| Volume | Toggle mute | +5% / −5% | Set to 20% or restore |
| CAVA output or input | Pause or resume that spectrum | | |
| Network, CPU, memory, GPU | | | Show details |
| Battery | Show details | | |
| Clock | Toggle date and seconds | | Show world clocks |

To customize the panel, edit `CFG_MODULES` and the matching `{out_name}` slots
in `MAIN_format_template`. Change `THEME_CATPPUCCIN_MACCHIATO` in
`CFG_REPLACE_TXT` to switch themes. The modules contain the lemonbar renderers
and their settings, for example `c_mem_threshold` in `mod_mem`; override a
setting with `MOD_MEM_init_vars` and a renderer with `MOD_MEM_draw_lemonbar`.
`CFG_LEMONBAR_FONTS` replaces the font list. A theme of your own must give colours as
`#RRGGBB`: lemonbar does not understand X11 names such as `white`.

The multiplexer consumes braces in the template, so keep raw `%{…}` out of it.
Use `<LB_RIGHT>` for the right side and `<LB_FG>`, `<LB_OUT>`, `<LB_IN>` for
colours, or define your own replacement in `CFG_REPLACE_TXT`.
Replacements also apply to window titles. Never put `%{A` in a replacement,
leave a value empty or start it with `{`.

# Writing a module

Use Bash and the shared event loop for new modules. A module supplies collection,
state updates and rendering functions; the runtime handles waiting, signals,
FIFO writes and child-process cleanup. Start with the timer example below, or
use the streaming example when another program supplies the data.

## Naming conventions

Modules call `com_*` functions and implement `mod_*` hooks. Module-specific
helpers use the filename without `mod_`, for example `nvidia_show_popup` and
`network_get_network_data`. Configuration hooks use `MOD_<NAME>_*`.
Shared CAVA helpers use `shared_cava_*` in `sc.functions`, which supports both
frame and stream renderers.

| Functions | Purpose |
| --- | --- |
| `com_module_run`, `com_module_draw` | Run the lifecycle and invoke the selected renderer |
| `com_backend_load` | Source `dzen2.functions` or `lemonbar.functions`; `com_module_run` calls it |
| `com_util_escape_markup` | Make outside text safe for the current backend |
| `com_event_run`, `com_event_set_timer`, `com_event_send_source_control`, `com_event_collect_wait`, `com_event_register_collector` | Event loop, timers and collectors |
| `com_snapshot_emit`, `com_snapshot_read` | Transfer complete arrays and dictionaries |
| `com_util_str_split`, `com_util_str_split_fields` | Split strings without I/O |
| `com_util_check_dependencies`, `com_util_generate_color_variables`, `com_util_build_replace_file` | Dependency checks, terminal colors and replacement configuration |
| `com_util_is_array`, `com_util_is_array_not_empty` | Inspect arrays |
| `com_util_apply_dictionary_value_format`, `com_util_update_threshold`, `com_util_extract_param_value` | Format metrics, evaluate thresholds and extract options |
| `com_util_create_log_scale`, `com_util_find_scale_point`, `com_util_ceil_division`, `com_util_bytes_to_gigabytes_rounded`, `com_util_cpu_get_adaptive_bar_params` | Numeric and chart helpers |
| `com_dzen2_*` | dzen2 drawing (`dzen2.functions`) and popups |
| `com_lemonbar_*` | lemonbar command and metrics (`lemonbar.functions`) |
| `com_x11_*` | X11 helpers |
| `com_log_info`, `com_log_error` | Diagnostics to stderr; `com_log_error` prefixes `[ERROR] ` for launcher highlighting |
| `shared_cava_*` | Shared CAVA configuration, process control and renderer selection |
| `com_legacy_publish`, `com_legacy_wait`, `com_legacy_read_line`, `com_legacy_request_redraw`, `com_legacy_read_sleep`, `com_legacy_sleep_forever` | Legacy external-module transport helpers; use the event API for new modules |

| Variables | Purpose / examples |
| --- | --- |
| `CFG_*` | Bar-wide configuration, such as `CFG_BACKEND` and `CFG_HEIGHT` |
| `c_*` | Module settings, such as `c_interval`, `c_visible_metrics_short` and `c_fn_create_file` |
| `g_<module>_*` | Module state, such as `g_nvidia_metric_values`, `g_cpu_bars_draw_args`, `g_mem_stats`, `g_battery_info` and `g_xkbd_metrics` |
| `g_network_*`, `g_disk_io_*` | Metric dictionaries, history arrays, chart scales and current view state |
| `g_shared_cava_*` | Shared CAVA samples, renderer mode, process IDs and control descriptors |
| `_com_<subsystem>_*` | Private library state, such as `_com_module_draw_fn` and `_com_event_wait_fd` |

Network/disk `c_dzen2_show_short_metric` configures the initial view;
clicks update `g_network_show_short_metric` / `g_disk_io_show_short_metric`.
Keyboard labels belong to `c_metrics_formatted`; the current keyboard snapshot
belongs to `g_xkbd_metrics`.

Declare scratch variables with `local` and descriptive `snake_case` names.
Use `_ref` for namerefs, `_fd` for descriptors and `_pid` for process IDs.
Names with a leading `_` are reserved for the library; do not use them for
module or config variables. Private library functions use `_com_*`.

A local of a library function gets a short prefix `_<2-4 letters>_`, unique to
that function, such as `_hsb_width`. The prefix is required when the function
takes a variable name (nameref, `printf -v`, `declare -n`) or touches module
variables, which includes calling module code; otherwise plain names are fine if
it calls no such function. Bash scope is dynamic, so a local hides a variable of
the same name from the function and all it calls, and the result is lost without
any error: with `f() { local out=done; printf -v "$1" %s "$out"; }`, after
`out=''; f out` the caller's `out` is still empty. Intentional scope sharing,
such as popup descriptors, belongs within the owning operation.

## Module popups

See [popup](lib/nolifebar/popup) for the popup API, examples, click routing and
lifecycle documentation alongside its implementation. It is sourced by `functions`.

## A complete timer module

Save this as `mod_clock` beside your bar configuration and make it executable
with `chmod +x mod_clock`:

```bash
#!/usr/bin/env bash
source "${MODULE_CORE_DIR:-$(dirname "$0")}/module"

mod_init_vars() {
    c_format='%(%H:%M)T'
}

mod_draw_default() {
    printf "${c_format}\n" -1
}

mod_loop() {
    com_event_run 1000 timer
}

com_module_run
```

Add it to your existing bar config:

```bash
CFG_MODULES+=(clock)

# Include {out_clock} in the template returned by MAIN_format_template.
# Minimal example; preserve your other placeholders in an existing config:
MAIN_format_template() { printf '{out_clock}\n'; }
```

Run your config with `nolifebar-start /path/to/config.rc` (or
`./bin/nolifebar-start /path/to/config.rc` from the checkout). The launcher supplies
`MODULE_CORE_DIR`, `RESOURCE_FILE`, `TMP_DIR`, `FIFO_FILE` and `MOD_NAME`.
It looks for `mod_clock` beside the config first, then in the installed module
directory. `clock` automatically maps to `MOD_CLOCK` configuration hooks and the
`{out_clock}` template placeholder; no additional registration is needed.

`com_module_run` applies initialization and config hooks, selects the renderer, and
calls `mod_loop`. `com_event_run 1000 timer` requests a tick every 1000 milliseconds,
without starting a collector. The runtime renders once at startup and again after
each event. `com_event_run` takes over the process and does not return during normal
operation. The example uses Bash's builtin time formatting, so it does not launch
`date` on every tick.

## Configure defaults and support multiple backends

Keep defaults in the module. Change them through config hooks:

```bash
MOD_CLOCK_init_vars() {
    c_format='%(%H:%M:%S)T'
}
```

The `c_` prefix denotes configuration values; `g_<module>_` denotes runtime state. These
are naming conventions, not mandatory config declarations.

The first line of a module sources [module](lib/nolifebar/module). It loads
`functions` and then the bar config; init hooks run later, in `com_module_run`, after
the module's defaults are set. A module that sources `functions` and
`$RESOURCE_FILE` itself keeps working. Use one form only: a config read twice
can wrap its own hooks in themselves.

A module can supply `mod_draw_dzen2`, `mod_draw_OTHER_BACKEND` and a plain-text
`mod_draw_default`. A config can supply a renderer without editing the module:

```bash
MOD_CLOCK_draw_dzen2() {
    printf '^fg(<WIDGET_TEXT_FG>)'
    printf "$c_format" -1
    printf '^fg()\n'
}
```

For `CFG_BACKEND=dzen2`, the first defined renderer wins:

| Priority | Function               | Defined in              |
|----------|------------------------|-------------------------|
| 1        | `MOD_CLOCK_draw_dzen2` | Config                  |
| 2        | `MOD_CLOCK_draw`       | Config, for any backend |
| 3        | `mod_draw_dzen2`       | Module                  |
| 4        | `mod_draw_default`     | Module fallback         |

`com_module_draw` invokes the selected function. The default `mod_render` calls
`com_module_draw` with no arguments. Keep data in worker state, or define `mod_render`
when your renderer needs arguments; for example,
`mod_render() { com_module_draw "$g_sensor_sample"; }`. All renderers for that module must accept
the same arguments. Do not make collection depend on the selected backend.

`com_module_run` reads `CFG_BACKEND` and sources `$CFG_BACKEND.functions` from the
module directory, if there is one. `com_dzen2_draw_*` therefore exist only with the
dzen2 backend and only inside hooks, renderers and callbacks, not at the top level
of a module or config. Popups load them in their own process with any backend.

## Handle clicks

Add an action handler to the clock module:

```bash
mod_init_draw() { g_clock_format=$c_format; }
mod_draw_default() { printf "${g_clock_format}\n" -1; }

mod_on_action() {
    case "$1" in
        1)
            if [[ $g_clock_format == '%(%H:%M)T' ]]; then
                g_clock_format='%(%H:%M:%S)T'
            else
                g_clock_format='%(%H:%M)T'
            fi
            ;;
    esac
}
```

Replace the configured dzen2 renderer above with this clickable version:

```bash
MOD_CLOCK_draw_dzen2() {
    printf '^ca(1, kill -USR1 %s)' "$$"
    printf "$g_clock_format" -1
    printf '^ca()\n'
}
```

`USR1` becomes action `1`; `USR2` becomes action `2`. The runtime calls
`mod_on_action` and then renders from the current state. You do not need a
signal trap, a redraw flag, a background renderer or a direct FIFO write.
Use `$$` in bindings: the C broker keeps the original module PID, including for
renderers defined in the config. `BASHPID` inside a callback is the worker PID.
Repeated pending signals of the same kind can coalesce; they are not a reliable
counter of every physical click.

## A complete streaming module

For a program that emits a full snapshot on each line, save this as `mod_sensor`.
`sensor-program --stream` is a placeholder: replace it with your actual command,
or override `c_source` in `MOD_SENSOR_init_vars`.

```bash
#!/usr/bin/env bash
source "${MODULE_CORE_DIR:-$(dirname "$0")}/module"

mod_init_vars() {
    c_source=(sensor-program --stream)
    g_sensor_sample=waiting
}

mod_collect() {
    exec "${c_source[@]}"
}

mod_on_data() {
    g_sensor_sample=$1
}

mod_draw_default() {
    printf '%s\n' "$g_sensor_sample"
}

mod_loop() {
    com_util_check_dependencies "${c_source[0]}"
    com_event_run
}

com_module_run
```

Enable `sensor` and `{out_sensor}` in your config just like the clock. Dependency
checks run after init hooks, so overriding the source command also changes which
executable is required.

The collector runs in a separate process. Assignments there do **not** change
worker variables: publish a snapshot on stdout and receive it in `mod_on_data`.
Use stderr for diagnostics. Start a streaming command once with `exec`, instead
of launching it again for every refresh.

Intermediate source records may be skipped when rendering is slower than
collection. Publish complete state, not increments such as "add one". Calculate
rates and retain history in the collector before sending the latest snapshot.
For a multi-device stream, select the desired device before records reach the
broker; `mod_nvidia` does this with `nvidia-smi -i`.

For periodic file-based collection and structured snapshots, see
[mod_disk_io](lib/nolifebar/mod_disk_io) and
[mod_network](lib/nolifebar/mod_network). They use `com_event_run 0 snapshot`,
`com_snapshot_emit` and `com_snapshot_read` to transfer arrays and dictionaries
without `eval`. Declare destination arrays in shared module state before the
collector starts. Dictionary keys use letters, digits, underscores and dots;
array indices are decimal numbers. Encoding and decoding use Bash builtins
without per-frame pipes or temporary files.

## Callback reference and output rules

| Function                                            | When / purpose                                                                       |
|-----------------------------------------------------|--------------------------------------------------------------------------------------|
| `mod_init_vars`                                     | Optional module defaults, before config overrides.                                   |
| `mod_loop`                                          | Required entry point; usually calls `com_event_run`.                                    |
| `mod_collect`                                       | Required for `line`/`snapshot` modes; runs once in a child. Its stdout carries data. |
| `mod_on_data "$record"`                             | Required for a source; updates worker state from a complete record.                  |
| `mod_on_action 1\|2`                                | Optional action handler; defaults to doing nothing.                                  |
| `mod_on_tick`                                       | Optional timer handler; defaults to doing nothing.                                   |
| `mod_render`                                        | Prints the frame; defaults to `com_module_draw`. Keep it short and use cached state.        |
| `com_event_run [milliseconds] [line\|snapshot\|timer\|idle]` | Defaults: `0 line`. `timer` requires a positive interval; `0 idle` has neither a collector nor periodic wakeups.       |

`com_event_set_timer milliseconds` changes/rearms the worker timer from `mod_on_data`,
`mod_on_action` or `mod_on_tick`; `0` disables it. Use it for animations and
scheduled actions. The renderer itself only prints the frame.

A line collector can opt into a control channel with `c_source_control=1`.
Callbacks then use `com_event_send_source_control 0|1` to send one value to the
collector and wake it with `SIGUSR2`. The collector defines what the values mean;
CAVA uses `1` to pause and `0` to resume. Source control is unavailable in
snapshot, timer and idle modes.

A periodic collector uses `com_event_collect_wait seconds` after publishing, preserving
the interval after collection completes. This helper is for snapshot collectors;
it requests a monotonic deadline from the broker and blocks on a permanent
notification pipe. For example:

```bash
declare -A g_sensor_values=()
mod_collect() {
    while true; do
        IFS= read -r g_sensor_values[load] < /proc/loadavg
        com_snapshot_emit g_sensor_values
        com_event_collect_wait 2 || return 1
    done
}
mod_on_data() { com_snapshot_read "$1" g_sensor_values; }
mod_draw_default() { printf '%s\n' "${g_sensor_values[load]:-...}"; }
mod_loop() { com_event_run 0 snapshot; }
```

A snapshot record is `name flag count length... :data`, repeated in the header
for every array. Flag `-` marks a dense indexed array, whose values have no
keys; flag `k` sends the key length before each value length. Lengths count bytes
in a local C locale, without changing the renderer's locale; the data follows the
first `:` and is cut by those lengths. Dictionary keys are sorted with Bash
builtins. The codec preserves empty values, whitespace, backslashes and Unicode,
and validates the full record before assigning destinations. List the same
destination arrays in emit/read, in any order. Names with a leading `_` are
reserved for the library. The 64 KiB limit includes the header. This is an
internal format: install the Bash library and broker together, rather than mixing
versions.

For additional collectors, define `mod_collectors_init` and call
`com_event_register_collector function_name` for each (up to eight). Each function
publishes snapshots and has its own `com_event_collect_wait` channel. The primary
collector receives the latest auxiliary snapshots through
`mod_collect_on_aux "$snapshot"` before its next wait completes. Maintain its
cached auxiliary values there; see the network module. Auxiliary EOF stops the
module. No temporary value files or per-wait processes are needed.

By default, identical source snapshots are suppressed against the last delivered
snapshot, including when a newer pending update replaces another. Set
`c_deduplicate_data=0` in a module's init hook to deliver repeated measurements.
This does not disable coalescing under load. Clicks and timer events are always
handled. Identical rendered frames are also suppressed; a replacement cancels an
obsolete pending frame even when the currently visible/partially written frame
already matches it.

A render must print a complete newline-terminated frame to stdout. **Do not open
`$FIFO_FILE` in event callbacks**: the broker owns it. Print `\n` to clear the
module, or print nothing to leave its current display unchanged. Rendering also
runs before the first sample arrives, so initialize a placeholder or render
nothing until data is available. Callback diagnostics belong on stderr; stdout
from a renderer becomes part of the bar. Callbacks should return success (`0`)
for normal operation, including when there is nothing to change; a nonzero
status stops the worker.

Keep source records, rendered frames and the composed bar below 64 KiB. Source
records are newline-delimited in `line` mode and NUL-delimited in `snapshot`
mode; their payloads must not contain NUL. Partial input is buffered until the
record is complete. Invalid/oversized source records are discarded, while
invalid renderer output stops the module. A partial record at EOF is discarded.

Unexpected collector EOF or a worker failure stops the module. The launcher
clears its display and stops its children, without automatically restarting it.
Check required executables before entering the loop; never add a crash-retry
loop to compensate for a missing dependency.

Initialization hooks run in this order, omitting undefined functions (shown for
`clock` with the dzen2 backend):

| Phase         | Hook order                                                                                    |
|---------------|-----------------------------------------------------------------------------------------------|
| Variables     | `mod_init_vars` → `mod_init_dzen2_vars` → `MOD_CLOCK_init_vars` → `MOD_CLOCK_init_dzen2_vars` |
| Drawing setup | `mod_init_draw` → `mod_init_dzen2_draw` → `MOD_CLOCK_init_draw` → `MOD_CLOCK_init_dzen2_draw` |

## Runtime and performance

The flow is collector → C broker → Bash worker → C broker → module FIFO →
multiplexer → replacer → backend. The broker handles signals directly and waits
with `poll`; it prioritizes actions over data and timers. Timer deadlines use a
monotonic clock, and missed ticks coalesce. Callbacks execute sequentially:
a long-running callback still delays the next action.

Processes and transport pipes are created at startup, not per frame. The
original Bash process execs the broker; the worker and collector remain alive.
The broker opens its output FIFO once in read/write mode so modules can start
before the multiplexer attaches. It finishes a partially written frame and
keeps only the latest pending frame when the reader is slow. The launcher owns
shutdown if the bar pipeline exits.

For new module code:

- Do not fork or start subprocesses per update for formatting, parsing, waiting
  or publishing. Use Bash builtins, arithmetic, arrays and parameter expansion.
- Prefer a persistent streaming source. When data acquisition genuinely requires
  a one-shot external command, keep it in the collector and account for its cost.
- Reuse data-source descriptors where the source permits it. Reopening a changing
  file can be necessary; creating temporary files/pipes just to parse an already
  available string is avoidable overhead.
- Keep source state separate from view state. A click should render cached data
  rather than trigger a fresh measurement.
- Do not use per-update `flock`, `sleep` commands, `$(...)`, pipelines or process
  substitutions for work that builtins can perform.

The synthetic benchmark is reproducible with:

```bash
make test/io-helper
bash test/perf-module-broker.bash --root /path/to/built/checkout
bash test/perf-module-broker.bash --root /path/to/built/checkout --snapshot
```

Measure the memory of all modules of a config, on a private Xvfb, with:

```bash
bash test/perf-memory.bash lib/nolifebar/cfg-lemonbar.rc [/path/to/built/checkout]
```

The transport benchmark exercises idle, repeated and changing input, bursts, ten clicks, and a slow
reader with a 4096-byte FIFO and frames larger than that FIFO. It measures the
whole module process tree after startup and before shutdown. `strace`/ptrace is
required; a permission failure is reported as unavailable measurements and exits
unsuccessfully. Use the same script, sample count, environment and source mode
for both checkouts. Counts and latency can vary with scheduling, tracing overhead and coalescing.
Click latency ends only when the complete frame acknowledging that click has
arrived, including any time spent finishing an earlier partial frame.

Measured on 2026-09-24 against `22f148c`, with 100 samples per scenario:

| Steady-state measurement | Line, before → after | Snapshot, before → after |
|---|---:|---:|
| Processes | 3 → 3 | 3 → 3 |
| Total open FDs (stable before/after run) | 17 → 13 | 17 → 15 |
| `pipe2` | 0 → 0 | 283 → 0 |
| `dup2` | 1116 → 0 | 2324 → 0 |
| `close` | 558 → 0 | 1728 → 0 |
| `fcntl` | 3720 → 242 | 7558 → 478 |
| `wait4` | 1102 → 726 | 2032 → 1300 |
| Maximum observed complete-click-frame latency | 5.70 → 4.88 ms | 71.82 → 2.36 ms |

Both new runs recorded zero process creation/exec, opens, temporary pipes/files,
duplications and closes after startup. Bash still checks descriptor flags during
`read`; child supervision still calls `wait4`. These figures cover the synthetic
transport and snapshot codec, not hardware acquisition or arbitrary renderers.
CPU, memory, disk, battery and network must read changing kernel files; those
opens/redirections are source I/O. Network initialization builds logarithmic
scales; SSID queries run `iwgetid` on connection changes; OpenVPN queries systemd
at startup. External streams and the Xft title formatter remain persistent.
Popups, volume commands and explicit CAVA start/stop are user actions with their
own process/I/O costs. Legacy helpers also retain their old costs.

## Module renderer interfaces

All 16 shipped modules use the event loop. `com_legacy_publish`, `com_legacy_wait`,
`com_legacy_read_line`, `com_legacy_read_sleep` and `com_legacy_sleep_forever` remain only for compatibility
with external modules; do not use them in new event callbacks or collectors.
Renderers receive module data as arguments or read cached module state, and
print a complete frame to stdout. For example:

```bash
MOD_PULSE_draw_plain() {
    local volume=$1 muted=$2 sink=$3
    printf '%s: %s%% (%s)\n' "$sink" "$volume" "$muted"
}
```

Keyboard renderers take no arguments and read cached `g_xkbd_metrics`. OpenVPN
renderers take no arguments and read `g_openvpn_services_status`. UA Alerts renderers
take no arguments. Title renderers receive one title argument; the built-in dzen2 source truncates/escapes the title and runs the
persistent Xft formatter with `c_dzen2_fonts`. Keep diagnostics on stderr and
let the broker own all writes to `$FIFO_FILE`.

XMonad renderers take no arguments and read cached `g_xmonad_state`. `mod_xmonad`
follows the `_XMONAD_LOG_*` root window properties with one persistent
`xprop -spy`; an empty value means there is nothing to show:

| Key | Property | Example |
| --- | --- | --- |
| `layout` | `_XMONAD_LOG_LAYOUT` | `tall`, `Mirror Tall` |
| `position` | `_XMONAD_LOG_POSITION` | `2/7`: focused window / number of windows |
| `hidden` | `_XMONAD_LOG_HIDDEN` | `3`: windows the layout does not show |
| `float` | `_XMONAD_LOG_FLOAT` | `1`: the focused window is floating |
| `key_prefix` | `_XMONAD_LOG_KEY_PREFIX` | `M-x`: prefix waiting for the next key |

xmonad must publish these properties as UTF-8 strings from its log hook, for example with
`xmonadPropLog'` from `XMonad.Hooks.StatusBar`. A minimal
working config is in [examples/xmonad.hs](share/nolifebar/examples/xmonad.hs),
installed as `$prefix/share/nolifebar/examples/xmonad.hs`. `c_layout_icons` maps a layout
description to dzen2 markup; a layout without an entry is shown by name:

```bash
MOD_XMONAD_init_vars() {
    c_layout_icons["tall"]="^i(/path/to/tall.xbm)"
    c_layout_icons["My Layout"]="▦"
}
```

With dzen2 the window counters are drawn in two rows in `<FN_2_ROWS>`: position
above, hidden windows below. The layout icon accepts mouse actions, sent through `xmonadctl` to the
`XMonad.Hooks.ServerMode` hook from the example. Set a command to an empty
string to disable it; without `xmonadctl` the state is shown but not clickable:

| Action | Setting | Default |
| --- | --- | --- |
| Left click | `c_layout_click_cmd` | `xmonadctl default-layout` |
| Wheel up | `c_layout_wheel_up_cmd` | `xmonadctl next-layout` |
| Wheel down | `c_layout_wheel_down_cmd` | `xmonadctl prev-layout` |

dzen2 renderers of metric modules can use `com_dzen2_draw_metrics` for flags
with a short and a long view, and `com_dzen2_draw_io` for flags with an rx/tx
history chart; see `dzen2.functions`. `mod_disk_io` and `mod_network` are the
examples.

CAVA retains its separate streaming compatibility adapter, which normalizes
samples using Bash builtins. Its control pipe is allocated by the broker at
startup; toggling pause does not allocate another pipe.

CAVA frame renderers receive one comma-separated sample as their argument:
`MOD_CAVA_OUT_draw_frame_dzen2 "$sample"` in config, or
`mod_draw_frame_dzen2 "$sample"` in the module. Use the corresponding
`MOD_CAVA_IN` prefix for input visualization. Generic frame hooks are
`MOD_CAVA_OUT_draw_frame` and `mod_draw_frame`; the final module fallback is
`mod_draw_frame_default`.

Config overrides precede module defaults. Within each level, backend-specific
hooks precede generic hooks, and a frame hook precedes the corresponding stream
hook. Existing configured `*_draw_dzen2` stream functions still read stdin in a
persistent adapter; complete output frames may coalesce. Prefer frame hooks for
new CAVA renderers. Starting CAVA again after a user click is explicit control,
not automatic recovery after failure.

# Debugging

## Debug the Pipe Data Sent to the Backend (dzen2) Application

Print colored text lines sent to the backend:

    DEBUG=true ./bin/nolifebar-start  ./lib/nolifebar/cfg-top-bar.rc

## Debug Backend (dzen2) Application FPS

You can check how many text lines per second are sent via the pipe to the backend application:

    DEBUG_FPS=true ./bin/nolifebar-start  ./lib/nolifebar/cfg-top-bar.rc

## Check process and descriptor overhead

Trace startup, normal updates and clicks separately. `trace=fork` alone misses
processes created through `clone`/`vfork`:

```sh
strace -f -c -e trace=process ./bin/nolifebar-start /path/to/config.rc
strace -f -c -e trace=openat,close,pipe,pipe2,dup,dup2,dup3,fcntl,unlink \
    ./bin/nolifebar-start /path/to/config.rc
```

Startup and popup processes are expected. Investigate repeated process creation
or temporary files during ordinary updates, and distinguish source I/O from
formatting/transport overhead. These commands require permission to use ptrace.
