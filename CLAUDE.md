# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

nolifebar is a Unix status bar generator with dzen2 and lemonbar backends. It's written in C and bash, using autotools for building, and includes Nix flake support for development.

## Build Commands

### Standard Build

Just run `make`. But you can run full command when need 
```bash
autoreconf --install
./configure
make
```

### Testing
```bash
make test                   # Run all tests (bash script tests)
make test-01-functions      # Run only functions test
make test-02-replacer       # Run only replacer test
make test-nolifebar-fn-xft  # Test font functionality
make test-07-nvidia         # NVIDIA CSV, event transport and real dzen2 renderer
make test-08-lemonbar       # Frames, escaping, limits and bindings without X
make test-visual            # Panel screenshots and lemonbar clicks (needs Nix)
make test-visual-update     # Replace the expected pictures
make snapshot-record        # Record data for modules that have none
nix flake check             # Build the package and run the visual test in a sandbox
```

### Visual panel tests

`test/visual/` runs `cfg-top-bar.rc` and `cfg-lemonbar.rc` with recorded module
data. A config hook replaces `mod_collect`. The renderer, broker, multiplexer,
replacer and dzen2 or lemonbar run on a private Xvfb. See `test/README.md`.

Pictures use `<program>-<scenario>.png` with `dzen2` or `lemonbar` and
`normal`, `alert` or `no-data`. Use `make test-visual SCENARIOS=lemonbar-alert`
for one picture, `SCENARIOS=alert` for both programs or `SCENARIOS=lemonbar`
to include `lemonbar-clicks`. That scenario checks a burst and real mouse
events. It has no expected picture and is skipped on update.

- Run `make test-visual` after changing a renderer, drawing function, theme,
  either shipped config, the broker/launcher or the dzen2 revision in `flake.lock`.
- New module in `CFG_MODULES`: run `make snapshot-record`; it records only modules
  without data. When a module's snapshot fields change, re-record just that one
  with `make snapshot-record MODULES=name`. `DURATION` defaults to 90 seconds,
  enough to fill the network and disk history. Then update the pictures.
- Update pictures only through `make test-visual-update` (Nix pins the fonts),
  after looking at `test/visual/out/*.actual.png` and `*.diff.png`. Never update
  them just to make a failing test pass; explain the visible change.
- Files starting with `# synthetic` are handwritten (NVIDIA, CAVA, the `alert`
  scenario); recording keeps them unless `FORCE=1`. Update their fields by hand.
- Review recorded files before committing: titles, SSID and the audio sink are
  replaced automatically, anything a new module exposes is not.
- `git add` new files first: Nix flakes ignore untracked files.
- Never start a test panel from a config named `cfg-top-bar.rc`. The launcher
  uses `/tmp/nolifebar--<config name>`, so it would break the user's live panel.

### Testing Install Target
To test the install target without system-wide installation, use a temporary directory:
```bash
autoreconf --install
./configure --prefix=/tmp/nolifebar-test
make
make install
# This installs to /tmp/nolifebar-test/
```

## Architecture

### Core Components

- **C Programs** (`src/`): Core utilities for X11 integration, multiplexing, and data processing
  - `nolifebar-module-broker.c` - Persistent per-module event broker: signals, timers, bounded buffering and FIFO writes
  - `nolifebar-multiplexer.c` - Merges multiple named pipes and formats output
  - `nolifebar-xtitle.c` - Gets current window title
  - `nolifebar-xworkspaces.c` - Workspace status using XCB
  - `nolifebar-pa-status.c` - PulseAudio volume/mute status
  - `nolifebar-kbd.c` - Keyboard layout and caps/num status
  - `nolifebar-throttle.c` - Throttles STDIN for performance
  - `nolifebar-replacer.c` - Text replacement engine

- **Bash Modules** (`lib/nolifebar/mod_*`): Individual status modules that output data
  - Each module is a self-contained bash script
  - Modules follow a lifecycle: `mod_init_vars` → `mod_init_draw` → `mod_loop` → `com_module_draw`
  - Configuration overrides via `MOD_*_init_vars()` functions

- **Core Library** (`lib/nolifebar/functions`): Shared bash functions without drawing
  - Utility functions: color generation, dependencies checking, positioning
  - `com_backend_load` sources `$CFG_BACKEND.functions`; `com_module_run` and the
    launcher call it after the config. Modules never source these files.

- **Backend files**: `dzen2.functions` (drawing, `CFG_DEFAULT_*`, CPU topology) and
  `lemonbar.functions` (bar command, `<LB_*>` replacements, metrics). Both define
  `com_util_escape_markup`. `com_dzen2_popup` sources the dzen2 file in its own process.
  - dzen2 drawing functions: `com_dzen2_draw_stacked_bar`, `com_dzen2_draw_h_stacked_bars`, `com_dzen2_draw_centered_bars`, `com_dzen2_draw_flags`, `com_dzen2_draw_log_history`
  - Shared renderers: `com_dzen2_draw_metrics` (short/long metric flags: disk_io, network, nvidia) and `com_dzen2_draw_io` (flags and rx/tx history: disk_io, network)

### Module System

New modules use the shared event API in `lib/nolifebar/events`, sourced through
`functions`, which `lib/nolifebar/module` loads. See [Writing a module](README.md#writing-a-module) for complete,
copyable examples and renderer precedence.

1. Start with `source "${MODULE_CORE_DIR:-$(dirname "$0")}/module"`, which loads
   `functions` and then the config; define module functions and call
   `com_module_run` once at the end. `functions` must not read the config itself:
   external modules source both, and a second read can recurse in config hooks.
2. Put defaults in `mod_init_vars`; config `MOD_<NAME>_init_vars` and backend
   hooks override them. Prefer conventions over extra config declarations.
3. Implement `mod_loop` using `com_event_run`. For a stream, implement `mod_collect`
   and `mod_on_data`; a timer-only module needs no collector.
4. Render newline-terminated text to stdout through `com_module_draw`/`mod_render`.
   The broker alone writes `$FIFO_FILE`; event callbacks must not open it.
5. The first frame can be rendered before any data arrives: renderers, including
   `MOD_<NAME>_draw*` in a config, must accept empty values. Keep collectors free
   of drawing, so snapshots hold data and can be recorded for the visual test.
6. Handle USR1/USR2 as `mod_on_action 1/2`, outside signal traps. Use `$$` in
   backend click bindings: the original module PID becomes the C broker, while
   a persistent Bash worker executes callbacks.
7. Escape outside text (window titles, SSIDs, desktop and process names, device
   models) before adding markup, or `^ca(1,cmd)` in a title becomes a click command:

   ```bash
   local title=$1
   com_util_escape_markup title    # takes the variable name, changes it in place
   printf '^fg(<FG>)%s^fg()\n' "$title"
   ```

   It follows `CFG_BACKEND`. Popups are always dzen2: call it inside the `-render`
   function, where the dzen2 version is loaded, or use `${text//^/^^}` for text
   prepared earlier. Escape once, and each value rather than the finished frame.

The collector and worker have separate state. Transfer complete snapshots;
perform delta calculations/history accumulation before publishing, because
intermediate source records may coalesce. Render from cached state on a click.
Renderer selection permits backend implementations in either the module or the
config; config overrides take precedence. Preserve this and CAVA's legacy stream
adapter when changing the API. Source EOF/worker failure stops the module and
clears its value; never automatically restart failed modules or missing commands.
One exception: `mod_network` starts `ping` again 30 s after it exits, because
without network the module and the source are fine.

### Module event broker

Each module runs one C broker, which keeps the original module PID, polls
collector data, worker replies and signals, keeps the latest complete source
record, serializes callbacks, and alone writes complete frames to the module
FIFO. It sends length-prefixed
render/data/action/tick/EOF events to the persistent Bash worker; the worker
returns NUL-delimited `F` frames or `X` discard replies. Worker command
`T<ms>\0` sets a timer. A line collector with `c_source_control=1` gets a
wait channel and enables `--source-control`; callbacks can call
`com_event_send_source_control 0|1` to send `S<0|1>\0`. The broker validates
the mode and value, forwards only the value byte, then wakes the collector with
`SIGUSR2`. CAVA interprets `1` as pause and `0` as resume. Snapshot collectors
instead request waits with `\001W<ms>\0`; source control is rejected there and
in timer/idle modes. Protocol values are defined by enums in
`src/nolifebar-module-broker.c` and mirrored as readonly constants in
`lib/nolifebar/events`; install both together.

### Naming contract

Modules call `com_*` and implement `mod_*`; shared CAVA helpers use
`shared_cava_*` in `sc.functions`. Internal module functions use the module's
filename prefix without `mod_`. Preserve all lifecycle/event/frame hooks and
`MOD_<NAME>_*` configuration hooks and renderer precedence.

Names with a leading `_` are reserved for the library; modules and configs do
not use them for their variables. The snapshot codec refuses `_emit_*` and
`_read_*` arrays.

Settings use `c_*`, module state `g_<module>_*`, and shared CAVA state
`g_shared_cava_*`. Private library state/functions use `_com_*`. Declare scratch
variables `local`; use `_ref`, `_fd` and `_pid` suffixes for namerefs, descriptors
and process IDs. Keep `CFG_*`, launcher exports, Bash special variables, metric
keys and units unchanged.

A local of a library function gets a short prefix `_<2-4 letters>_`, unique to
that function: `_hsb_width` in `_com_dzen2_draw_h_single_bars`. The prefix is
required when the function takes a variable name (nameref, `printf -v`,
`declare -n`) or touches module variables, which includes calling module code;
otherwise plain names are fine if it calls no such function. Bash scope is
dynamic, so a local hides a variable of the same name from the function and all
it calls, and the result is lost without any error: with
`f() { local out=done; printf -v "$1" %s "$out"; }`, after `out=''; f out` the
caller's `out` is still empty. `test/01-functions.spec.bash` checks the prefixes.

| Functions / variables | Purpose |
| --- | --- |
| `com_module_run`, `com_module_draw` | Module lifecycle and renderer dispatch |
| `com_event_run`, `com_event_set_timer`, `com_event_send_source_control`, `com_event_collect_wait`, `com_event_register_collector` | Event transport, timers and collectors |
| `com_snapshot_emit`, `com_snapshot_read` | Structured snapshots |
| `com_util_*`, `com_x11_*` | Utilities and X11 helpers |
| `com_backend_load`, `com_dzen2_*`, `com_lemonbar_*` | Backend file and its functions |
| `com_log_info`, `com_log_error` | Module diagnostics to stderr; `[ERROR]`-prefixed lines are highlighted by the launcher |
| `shared_cava_*` | Shared CAVA helpers, including frame and stream renderer selection |
| `com_legacy_*` | Legacy external-module transport helpers |
| `c_interval`, `c_visible_metrics_short`, `c_fn_create_file` | Module settings |
| `g_nvidia_metric_values`, `g_cpu_bars_draw_args`, `g_xkbd_metrics` | Module state |
| `g_shared_cava_*` | Shared CAVA state |
| `_com_module_draw_fn`, `_com_event_*`, `_com_snapshot_*`, `_com_legacy_*` | Private library implementation |

See the [naming conventions and function reference](README.md#naming-conventions)
for details. Preserve CAVA stream renderer support.

### Locale when parsing command output

- Run external commands whose output is parsed with `LC_ALL=C`, scoped to the
  producer command or collector process. Do not change the locale globally:
  clocks and user text should retain the user's locale.
- Prefer machine-readable output and explicit columns. Journal messages retain
  their producer's language; query service properties instead of matching
  translated messages. `/proc`, `/sys` and internal protocols are locale-independent.
- Test with a different inherited locale and `LANGUAGE`, checking that parsed
  producers receive `LC_ALL=C` and the caller's locale remains unchanged.

### Module performance principles

These are requirements for new code and refactors, not a claim that all existing
helpers already meet them:

- **No per-update forks/subshells for processing or transport.** Parsing,
  formatting, rendering, waiting and publishing should use builtins or persistent
  processes. Avoid `$(...)`, process substitutions, external `sleep`, and shell
  pipelines in the update path when equivalent builtin operations suffice.
- Start a streaming data source once, preferably with `exec`. Additional process
  creation is acceptable when genuinely required to acquire data, or for explicit
  user actions such as a popup; keep acquisition in the collector and explain
  unavoidable recurring costs. Initialization/cleanup are separate from the
  update path, but should still avoid unnecessary work.
- **Minimize opens and resource creation unrelated to data acquisition.** Reuse
  transport pipes and descriptors. Do not create temporary files, FIFOs, lock
  files or pipes per frame to process strings already in memory. In particular,
  `<<<` can allocate a pipe or a temporary file even without forking.
- Keep a source FD open where its semantics permit it; reopening a changing or
  special file may be necessary for fresh data. Do not trade correctness for
  avoiding a necessary data-source open. Close unused inherited descriptors and
  avoid redundant `dup`/restore cycles in frequently called functions.
- Preserve one FIFO writer, bounded buffers and complete frames. No per-update
  `flock`, unbounded queues, or periodic wakeups just to look for pending clicks.
  Callbacks must remain short: the broker cannot preempt a slow Bash renderer.
- Verify performance claims with syscall traces, separating initialization,
  steady updates, source I/O and user actions. Use `strace -f -e trace=process`
  for process creation (not just `trace=fork`), and trace `openat`, `pipe/pipe2`,
  `dup/dup2/dup3`, `fcntl`, `close` and `unlink` for descriptor/file overhead.
  Test partial records, slow consumers, clicks under load and child cleanup when
  changing the transport; use the existing module-broker regression suite.

All 16 shipped modules use the event API. Renderers print complete frames to
stdout, never to a FIFO or a result variable (CAVA's explicitly supported legacy
stream adapter is the exception to the frame callback shape). Diagnostics go to
stderr through `com_log_info`/`com_log_error`: plain stderr lines are info,
`[ERROR] `-prefixed lines are errors and the launcher highlights them. Preserve
config/backend precedence and init hooks when changing this.

Use `com_event_collect_wait seconds` in snapshot collectors and `com_event_set_timer ms` in
worker event hooks (`0` disables). `com_event_run 0 idle` is for static clickable
modules. Network registers auxiliary snapshot collectors with
`mod_collectors_init` / `com_event_register_collector`; each has a separate wait channel,
and the primary collector merges values via `mod_collect_on_aux` before its next
wait completes. Unexpected source EOF stops the module without restarting it.

Snapshots use byte-length fields, stable builtin dictionary sorting and atomic
validation before assignment. Repeated source snapshots are suppressed by
default against the last delivered value; `c_deduplicate_data=0` disables this,
but not coalescing.
Output deduplication must account for displayed, partial and pending frames.

Run `test/perf-memory.bash CONFIG [CHECKOUT]` on both checkouts for changes to what
modules load. Run `test/perf-module-broker.bash` with and without `--snapshot` against both built
checkouts for changes to the transport. It reports ptrace restrictions explicitly.
See README for the 2026-09-24 comparison with `22f148c`: the new steady transport
has no process creation, temporary pipes/files, opens, dup or close operations.
Bash `read` still uses `fcntl`, and supervision uses `wait4`; kernel source reads,
SSID queries, initialization and user-triggered popups are separate costs. Legacy
external-module helpers retain their old costs and are not the event API.

### Build System

- **autoconf/automake**: Main build system with conditional compilation
- **configure.ac**: Defines optional components that can be disabled (e.g., `--disable-nolifebar-multiplexer`)
- **Nix flake**: Development environment with all dependencies including custom dzen2 fork;
  `apps.<system>.test-visual` and `checks.x86_64-linux.visual` run the visual test
- **Dependencies**: X11, XFT, XCB libraries, optionally PulseAudio

### Key Directories

- `src/` - C source files for core utilities
- `lib/nolifebar/` - Bash modules, core functions, `cfg-top-bar.rc` and `cfg-lemonbar.rc`
- `bin/` - Shell scripts and entry points
- `share/nolifebar/` - Static resources (icons, etc.)
- `test/` - Test specifications for bash functions
- `test/visual/` - Panel screenshot test: recorded module data and expected pictures

### Configuration

- `cfg-top-bar.rc` - Main configuration file defining modules, themes, and module-specific settings
- `cfg-lemonbar.rc` - Text panel using lemonbar-xft and dzen2 popups
- Theme system with color replacement via `CFG_REPLACE_TXT`
- Configs hold settings and the template only. Put a renderer in the module as
  `mod_draw_<backend>` and its settings in `mod_init_<backend>_vars`. Do not test
  `CFG_BACKEND` in a module when a backend hook can do the job.

Keep plain-text renderers as fallbacks for every backend. Preserve config
overrides and CAVA's frame and legacy stream selection.

- Keep `stdbuf -i0`. Lemonbar reads one line per wakeup. Buffered stdin can
  hide the rest of a burst until the next write.
- Limit the expanded line to 4095 bytes and 64 click areas (`-a 64`).
  Keep CAVA glyphs contiguous with one left-click area per spectrum. The user
  explicitly ruled out sending a lemonbar command per glyph.
- Give theme colours as `#hex`, lemonbar does not understand X11 colour names.
- Escape `%{` as `% {` in outside text. The multiplexer consumes braces in
  the template, so insert alignment and colours via replacements such as
  `<LB_RIGHT>`. Replacements run after escaping. Never include `%{A`, start
  a value with `{` or use an empty value.

## Drawing Functions Reference

`dzen2.functions` provides four main drawing functions for creating dzen2-compatible visual elements:

### `com_dzen2_draw_stacked_bar`

Creates horizontal stacked progress bars. Used for memory usage, disk usage, etc.

**Function signature:**
```bash
com_dzen2_draw_stacked_bar result_var [options]
```

**Parameters:**
- `-width N` - Bar width in pixels (default: 100)
- `-height N` - Bar height in pixels (default: 4)
- `-max_value N` - Maximum value for percentage calculation (default: 100)
- `-values "v1,v2,v3"` - Comma-separated values to display
- `-fg_colors "c1,c2,c3"` - Comma-separated foreground colors (default: `CFG_DEFAULT_STACK_COLORS`)
- `-padding N` - Padding between segments (default: 1)
- `-bg color` - Background color (default: `<WIDGET_BG>`)
- `-draw_outline` - Draw outline around the bar

**Example usage:**
```bash
# From mod_mem - memory usage bar
com_dzen2_draw_stacked_bar mem_bar \
    -width $((width - c_popup_line_height)) \
    -height $((c_popup_line_height / 2)) \
    -draw_outline \
    -fg_colors '<POPUP_BAR1>,<POPUP_BAR2>,<POPUP_BAR3>,<POPUP_BAR4>,<POPUP_BAR5>' \
    -values "${zfs_arc_size},${mem_used_other},${mem_shared},${mem_buffers},${mem_cached}" \
    -padding 1 \
    -max_value "${mem_total}"
```

### `com_dzen2_draw_h_stacked_bars`

Creates vertical stacked bars arranged horizontally. Used for CPU usage per core.

**Function signature:**
```bash
com_dzen2_draw_h_stacked_bars result_var [options]
```

**Parameters:**
- `-bar_width N` - Width of each bar (default: 4)
- `-height N` - Height of bars (default: `CFG_HEIGHT - 2`)
- `-bottom_margin N` - Bottom margin (default: 1)
- `-max_value N` - Maximum value for scaling (default: 100)
- `-stacks N` - Number of stacks per bar (default: 1)
- `-values "v1,v2,v3"` - Comma-separated values
- `-fg_colors "c1,c2,c3"` - Colors for each stack level
- `-bar_padding N` - Padding between bars (default: 1)
- `-stack_padding N` - Padding between stacks (default: 1)
- `-bg color` - Background color (default: `<WIDGET_BG>`)
- `-border_fg color` - Border color (default: `<WIDGET_BORDER>`)
- `-text string` - Text overlay
- `-text_fg color` - Text color (default: `<WIDGET_TEXT_FG>`)
- `-text_fn font` - Text font (default: `<WIDGET_TEXT_FN>`)

**Example usage:**
```bash
# From mod_cpu_bars - CPU core usage
com_dzen2_draw_h_stacked_bars cores_stats_dzen \
    "${CFG_DEFAULT_STACK_BAR_PARAMS[@]}" \
    -bar_width 3 \
    -text "CPU ${total_cpu_perc}%" \
    "${c_additional_core_params[@]}" \
    -max_value 1000 \
    -stacks 4 \
    -values "$result_cores"
```

### `com_dzen2_draw_centered_bars`

Creates Y-centered bars with upper and lower sections. Used for network I/O visualization.

**Function signature:**
```bash
com_dzen2_draw_centered_bars result_var upper_values_array lower_values_array [options]
```

**Parameters:**
- `-bar_width N` - Width of each bar (default: 2)
- `-height N` - Total height (default: `CFG_HEIGHT - 2`)
- `-max_value N` - Maximum value for scaling (default: 100)
- `-fg_colors "c1,c2"` - Colors for lower and upper bars
- `-bar_padding N` - Padding between bars (default: 1)
- `-stack_padding N` - Padding between upper/lower stacks (default: 1)
- `-bg color` - Background color (default: `<WIDGET_BG>`)
- `-border_fg color` - Border color (default: `<WIDGET_BORDER>`)
- `-text string` - Text overlay
- `-text_fg color` - Text color (default: `<WIDGET_TEXT_FG>`)
- `-text_fn font` - Text font (default: `<WIDGET_TEXT_FN>`)

**Example usage:**
```bash
# Network I/O history
com_dzen2_draw_centered_bars output \
    scaled_rx \
    scaled_tx \
    "${CFG_DEFAULT_CENTERED_BARS_PARAMS[@]}" \
    -text "NetIO" \
    "${c_additional_chart_params[@]}" \
    -height "$c_chart_height" \
    -max_value "$g_network_log_scale_max_value" \
    -stack_padding "$c_chart_stack_padding"
```

### `com_dzen2_draw_flags`

Creates flag-style indicators with ON/OFF states. Used for status indicators.

**Function signature:**
```bash
com_dzen2_draw_flags result_var short_names_dict status_dict keys_array [options]
```

**Parameters:**
- `-label string` - Label text (default: "")
- `-label_size N` - Label width (default: 45)
- `-label_highlight 0|1` - Highlight label when active (default: 0)
- `-color_on color` - Color when any flag is ON (default: `<WIDGET_ACTIVE>`)
- `-color_all_off color` - Color when all flags are OFF (default: `<WIDGET_INACTIVE>`)
- `-color_bg color` - Background color for flags (default: `<WIDGET_FLAG_BG>`)
- `-color_fg color` - Text color of the flags (default: empty; filled flags then use `-color_bg`, empty ones their border color)
- `-name_size N` - Width of each flag (default: 50)
- `-y_padding N` - Vertical padding (default: 2)
- `-fn_main font` - Main font (default: `<FN_MAIN>`)
- `-fn_2rows font` - Two-row font (default: `<FN_2_ROWS>`)
- `-fn_2rows_y_offset N` - Y offset for two-row font (default: 0)
- `-flag_align alignment` - Flag text alignment (default: `_CENTER`)
- `-flag_x_padding N` - Horizontal padding in flags (default: 1)

**Example usage:**
```bash
# Network status flags
com_dzen2_draw_flags metrics \
    g_network_metric_formatted \
    g_network_metric_alerts \
    "${selected_metrics}" \
    -label "NET" \
    "${CFG_DEFAULT_DRAW_FLAG_PARAMS[@]}" \
    -name_size 60 \
    -flag_align _LEFT \
    -flag_x_padding 3
```

### `com_dzen2_draw_metrics` and `com_dzen2_draw_io`

```bash
com_dzen2_draw_metrics result_var prefix short_var hide|show [com_dzen2_draw_flags options]
com_dzen2_draw_io prefix chart_text label
```

`com_dzen2_draw_metrics` draws flags from `prefix_formatted` and `prefix_alerts`
with the keys of `c_visible_metrics_short` when the variable `short_var` is 1,
else of `c_visible_metrics_long`. `hide` returns nothing for an empty list,
`show` keeps the label. `CFG_DEFAULT_DRAW_FLAG_PARAMS` override the given
options; `c_additional_render_params` of the module (and the old
`additional_render_params`) override both. `-name_size`, `-flag_align` and
`-flag_x_padding` are fixed by the function: given options and
`CFG_DEFAULT_DRAW_FLAG_PARAMS` do not change them, only the last two arrays do.

`com_dzen2_draw_io` prints a clickable frame from `prefix_{rx,tx}_history_values`,
`prefix_{rx,tx}_scales`, `prefix_log_scale_max_value`, `prefix_show_short_metric`
and the `prefix_metric_*` dictionaries. The chart also reads `c_chart_height`,
`c_chart_stack_padding` and `c_additional_chart_params`, so set them.
Example: `mod_draw_dzen2() { com_dzen2_draw_io g_disk_io "Disk" "SSD"; }`

### Color Theming

All drawing functions support theme integration through color placeholders:
- `<WIDGET_BG>` - Widget background
- `<WIDGET_BORDER>` - Widget border
- `<WIDGET_TEXT_FG>` - Widget text foreground
- `<POPUP_BAR1>`, `<POPUP_BAR2>`, etc. - Sequential bar colors
- `<WIDGET_ACTIVE>`, `<WIDGET_INACTIVE>` - State colors

Colors are resolved through the `nolifebar-replacer` tool using `$CFG_REPLACER_FILE`.

## Development Tips

- **C Program Development**:
  - Run `make` for testing changes in c programs

## Git Commit Guidelines

- Do not use emojis in commit messages
- Keep commit messages clear and descriptive
- Follow conventional commit format when applicable
