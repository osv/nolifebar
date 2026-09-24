A Unix way and easy-to-use tool for generating status bars.

![Build Status](https://github.com/osv/nolifebar/actions/workflows/build-and-test.yml/badge.svg)
![GitHub License](https://img.shields.io/github/license/osv/nolifebar)

# BUILD

    autoreconf --install
    ./configure
    make
    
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
FIFO transport and launcher. The regression tests require Python 3 and use mock
collectors and a mock backend; they do not require an X11 session.

# Writing a module

Use Bash and the shared event loop for new modules. A module supplies collection,
state updates and rendering functions; the runtime handles waiting, signals,
FIFO writes and child-process cleanup. Start with the timer example below, or
use the streaming example when another program supplies the data.

## A complete timer module

Save this as `mod_clock` beside your bar configuration and make it executable
with `chmod +x mod_clock`:

```bash
#!/usr/bin/env bash
source "$MODULE_CORE_DIR/functions"
[[ ! -f "$RESOURCE_FILE" ]] || source "$RESOURCE_FILE"

mod_init_vars() {
    c_format='%(%H:%M)T'
}

mod_draw_default() {
    printf "${c_format}\n" -1
}

mod_loop() {
    mod_events 1000 timer
}

mod_run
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

`mod_run` applies initialization and config hooks, selects the renderer, and
calls `mod_loop`. `mod_events 1000 timer` requests a tick every 1000 milliseconds,
without starting a collector. The runtime renders once at startup and again after
each event. `mod_events` takes over the process and does not return during normal
operation. The example uses Bash's builtin time formatting, so it does not launch
`date` on every tick.

## Configure defaults and support multiple backends

Keep defaults in the module. Change them through config hooks:

```bash
MOD_CLOCK_init_vars() {
    c_format='%(%H:%M:%S)T'
}
```

The `c_` prefix denotes configuration values; `g_` denotes runtime state. These
are naming conventions, not mandatory config declarations. Source the config
before calling `mod_run`; init hooks run after the module's defaults are set.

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

`mod_draw` invokes the selected function. The default `mod_render` calls
`mod_draw` with no arguments. Keep data in worker state, or define `mod_render`
when your renderer needs arguments; for example,
`mod_render() { mod_draw "$g_sample"; }`. All renderers for that module must accept
the same arguments. Do not make collection depend on the selected backend.

## Handle clicks

Add an action handler to the clock module:

```bash
mod_on_action() {
    case "$1" in
        1)
            if [[ $c_format == '%(%H:%M)T' ]]; then
                c_format='%(%H:%M:%S)T'
            else
                c_format='%(%H:%M)T'
            fi
            ;;
    esac
}
```

Replace the configured dzen2 renderer above with this clickable version:

```bash
MOD_CLOCK_draw_dzen2() {
    printf '^ca(1, kill -USR1 %s)' "$$"
    printf "$c_format" -1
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
source "$MODULE_CORE_DIR/functions"
[[ ! -f "$RESOURCE_FILE" ]] || source "$RESOURCE_FILE"

mod_init_vars() {
    c_source=(sensor-program --stream)
    g_sample=waiting
}

mod_collect() {
    exec "${c_source[@]}"
}

mod_on_data() {
    g_sample=$1
}

mod_draw_default() {
    printf '%s\n' "$g_sample"
}

mod_loop() {
    check_dependencies "${c_source[0]}"
    mod_events
}

mod_run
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
[mod_network](lib/nolifebar/mod_network). They use `mod_events 0 snapshot`,
`mod_snapshot_emit` and `mod_snapshot_read` to transfer arrays and dictionaries
without `eval`. Declare destination arrays in shared module state before the
collector starts. Dictionary keys use letters, digits, underscores and dots;
array indices are decimal numbers. These helpers currently use here-strings
while decoding; see the performance notes below.

## Callback reference and output rules

| Function                                            | When / purpose                                                                       |
|-----------------------------------------------------|--------------------------------------------------------------------------------------|
| `mod_init_vars`                                     | Optional module defaults, before config overrides.                                   |
| `mod_loop`                                          | Required entry point; usually calls `mod_events`.                                    |
| `mod_collect`                                       | Required for `line`/`snapshot` modes; runs once in a child. Its stdout carries data. |
| `mod_on_data "$record"`                             | Required for a source; updates worker state from a complete record.                  |
| `mod_on_action 1\|2`                                | Optional action handler; defaults to doing nothing.                                  |
| `mod_on_tick`                                       | Optional timer handler; defaults to doing nothing.                                   |
| `mod_render`                                        | Prints the frame; defaults to `mod_draw`. Keep it short and use cached state.        |
| `mod_events [milliseconds] [line\|snapshot\|timer]` | Defaults: `0 line`. `timer` requires a positive interval and has no collector.       |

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

The current implementation is **not** free of descriptor operations. `<<<` in
snapshot/CSV/drawing parsers creates a temporary pipe or, for larger input, a
temporary file. Callback output redirections duplicate and restore descriptors.
`read_sleep` creates a short-lived helper and a persistent FD on its first call.
These are existing optimization opportunities, not patterns to copy into new
code. Popups and explicit source start/stop actions can also create processes;
user-defined renderers must be assessed separately.

## Existing modules and CAVA compatibility

CPU, disk, network, NVIDIA, CAVA and time use the event loop. Other existing
modules may still use direct FIFO writes or `mod_publish`, `mod_wait` and
`mod_read_line`; these are legacy interfaces, not the template for a new module.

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
