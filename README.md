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
| Panel | Bash 5.1 or newer, `setsid`, dzen2 or lemonbar; popups always use dzen2 |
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
| Launcher and panel | `bash` 5.1 or newer, `setsid`, `stdbuf`, lemonbar with Xft |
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

# How it works

Each module makes one piece of the line, called a frame. All modules share
one panel. The template tells the panel where to put each frame.

```mermaid
%%{init: {"flowchart": {"curve": "linear"}}}%%
flowchart TB
  subgraph r2["apply the theme"]
    direction LR
    rt["replace.txt<br/>#quot;&lt;FG&gt;#quot; → #quot;#35;cad3f5#quot;"] --> rep["replacer<br/>#quot;^fg(#35;cad3f5)↓ 15KB<br/>MEM 42% 12:30:46#quot;"]
  end
  subgraph r1["fill the slots"]
    direction LR
    fmt["MAIN_format_template"] --> tpl["template.fifo<br/>#quot;^fg(&lt;FG&gt;){out_network}<br/>{out_mem} {out_time}#quot;"] --> mux["multiplexer<br/>#quot;^fg(&lt;FG&gt;)↓ 15KB<br/>MEM 42% 12:30:46#quot;"]
  end
  subgraph mem["mem module"]
    direction TB
    src["/proc/meminfo"] --> col["collector<br/>mod_collect<br/>com_snapshot_emit"]
    col -->|"data"| brk["mem broker"]
    wrk["worker<br/>mod_on_data, mod_render<br/>mod_draw_dzen2"] <-->|"data / #quot;MEM 42%#quot;"| brk
  end
  net["network …"]
  clk["time …"]
  mem -->|"out_mem<br/>#quot;MEM 42%#quot;"| r1
  net -.->|"out_network<br/>#quot;↓ 15KB#quot;"| r1
  clk -.->|"out_time<br/>#quot;12:30:46#quot;"| r1
  r1 --> r2
  r2 --> bar["dzen2<br/>#quot;↓ 15KB MEM 42% 12:30:46#quot;"]
  bar -->|"click, for example #quot;@mem popup#quot;<br/>stdout to in_panel"| r1
  classDef bash fill:#dbeafe,stroke:#2563eb,color:#111827
  classDef prog fill:#dcfce7,stroke:#16a34a,color:#111827
  classDef disk fill:#fef3c7,stroke:#d97706,color:#111827
  classDef ext fill:#f3e8ff,stroke:#9333ea,color:#111827
  classDef brief fill:#f3f4f6,stroke:#6b7280,color:#374151,stroke-dasharray:5 4
  class col,wrk,fmt bash
  class brk,mux,rep prog
  class src,tpl,rt disk
  class bar ext
  class net,clk brief
  style mem fill:none,stroke:#6b7280
  style r1 fill:none,stroke:#6b7280
  style r2 fill:none,stroke:#6b7280
```

Blue means Bash, green means C, yellow marks pipes and files, and purple marks
the bar. `mem` is shown in full, `network` and `time` only by their frames.

- **Modules.** In Bash, `com_event_run` starts a worker and, if needed, a
  collector. The module shell then runs `exec nolifebar-module-broker`,
  so the C broker keeps the module's PID.
  - The collector reads the source in `mod_collect`, without adding markup.
    For snapshots it uses `com_snapshot_emit` to send the data and
    `com_event_collect_wait` to wait for the next sample.
  - The broker sends events to the worker. The worker updates its state in
    `mod_on_data`, `mod_on_action` or `mod_on_tick`. The `time` module has
    no collector. Its broker's timer triggers `mod_on_tick`.
  - The worker sends a frame back to the broker. Usually `mod_render` calls
    `com_module_draw`, which calls the renderer for the bar, `mod_draw_<backend>`.
- **Transport.** Only the broker writes to the module's named pipe (FIFO),
  for example `out_mem`. Each module has its own broker and FIFO, and a second
  FIFO, `in_mem`, which the broker reads for clicks and script messages.
- **Panel.** `nolifebar-multiplexer` keeps the last frame from each
  FIFO. On each change it fills the `{out_name}` slots and prints the whole
  line. `nolifebar-replacer` replaces names such as `<FG>` with theme colours.
  With `DEBUG=true` or `DEBUG_FPS=true` the line also passes
  `debug_pipe_or_print_fps`, which shows it or counts frames.
- **Control.** The launcher reads `in_panel`, which takes the output of the
  bar and of scripts. It passes `@<module> TEXT` to the module and writes the
  result of `MAIN_format_template` to `template.fifo`, at startup and for each
  `@panel TEXT`.

## What happens to a line

Here is a dzen2 example with three short frames.

| Step | Who does it | Text |
| --- | --- | --- |
| Template | `MAIN_format_template` | `^fg(<FG>){out_network} {out_mem} {out_time}` |
| Module frames | The workers render them and the brokers write them | `↓ 15KB`, `MEM 42%`, `12:30:46` |
| After the multiplexer | `nolifebar-multiplexer` fills the slots | `^fg(<FG>)↓ 15KB MEM 42% 12:30:46` |
| After the replacer | `nolifebar-replacer` looks up `<FG>` in `replace.txt` | `^fg(#cad3f5)↓ 15KB MEM 42% 12:30:46` |
| On screen | dzen2 draws the line in the new colour | `↓ 15KB MEM 42% 12:30:46` |

## Control a running panel

The files live in `/tmp/nolifebar--<config name>/`. Use the file name of
your config, including the extension. For example, to show just the clock
and then put memory and network before it, run these Bash commands one at a time.

The template can also be written directly.

```bash
dir=/tmp/nolifebar--cfg-top-bar.rc
fifo=$dir/template.fifo
[[ -p $fifo ]] && printf '%s\n' '{out_time}' > "$fifo"
[[ -p $fifo ]] && printf '%s\n' '{out_mem} {out_network} {out_time}' > "$fifo"
```

Check `[[ -p $fifo ]]` first. Otherwise you may create a plain file when
the panel is stopped. A stale FIFO with no reader can still block a write.

Each line replaces the whole template until the next write or restart.
Use only modules in `CFG_MODULES`. A module keeps running when you hide it.

## Messages to the panel

The launcher reads lines from one named pipe, `in_panel`, in the same
directory. The bar's stdout goes there too, so a click command only has to
print a line.

| Line | Effect |
| --- | --- |
| `@<module> TEXT` | `mod_on_action TEXT` of the module, then it draws again |
| `@panel TEXT` | `MAIN_format_template TEXT`, its output becomes the template |

Any other line is written to the log and ignored. Nothing from `in_panel` is
ever run as a command. A module name has letters, digits, `_` and `-`; `panel`
is reserved. A line for a module can be up to 4095 bytes.

`MAIN_format_template` is called once at startup with an empty `$1`, then for
each `@panel TEXT` line. For a lasting change of the panel, edit it in your
config. This function shows just the clock after `@panel clock`:

```bash
MAIN_format_template() {
    case "$1" in
        clock) printf '%s\n' '{out_time}' ;;
        *)     printf '%s\n' '{out_network} {out_mem} {out_time}' ;;
    esac
}
```

**A button on the bar.** dzen2 runs `^ca` commands with `$SHELL -c`; the panel
and the popups give it `/bin/sh`, so that a click does not read `~/.zshenv`.
With dzen2 the command prints the line, as in
`^ca(1, echo @panel clock)clock^ca()`. With lemonbar the command is the line
itself, `%{A1:@panel clock:}clock%{A}`: `com_lemonbar_start` prints a command
which starts with `@` to the panel without starting a process. It runs other
commands with `bash -c` and sends their output to the log. Put lemonbar click
areas into a module frame, the multiplexer consumes braces in the template.

**A button in a popup.** A popup reads the output of its own dzen2, so send
the message with `com_msg_send NAME TEXT` from the handler. It works in
popups, modules and configs:

```bash
example_show_popup() {
    com_dzen2_popup -title Panel -width 320 -rows 1 \
        -render example_popup_render -on_action example_popup_action
}
example_popup_render() {
    printf '^ca(1, echo CLOCK)[Show only the clock]^ca()\n'
}
example_popup_action() {
    case $1 in
        CLOCK) com_msg_send panel clock ;;
        *) return 1 ;;
    esac
}
```

`com_msg_self TEXT` sends to the module which opened the popup: a popup is a
separate process, so it cannot change the module's variables itself. For
example, `com_msg_self view` switches the view of the module.

**A hotkey of the window manager** or another script writes to the pipe
itself. For xmonad:

```haskell
((modm, xK_c), spawn "f=/tmp/nolifebar--cfg-top-bar.rc/in_panel; [ -p $f ] && echo '@panel clock' 1<>$f")
```

The key shows the clock only with a template which handles `clock`, as the
`MAIN_format_template` above. Open the pipe with `1<>`: the open does not wait
for a reader. Check `-p`
first, otherwise you create a plain file while the panel is stopped.

A busy module does not hold back a sender: it keeps up to 4 KB of messages and
drops new ones with an error in the log. A message for a stopped module is lost.
The messages which arrive keep the order of one sender and are never merged.

The limit: a write waits if the panel or a module broker is stopped, for example
by `SIGSTOP`, or the bar no longer reads, and 64 KiB are already queued. Do not
call `com_msg_send` from `MAIN_format_template`: it runs in the reader of
these messages.

To try a colour, edit the `<FG>` entry in `replace.txt` in place. The replacer
reads the file again and sends the last line to the bar as soon as the file
changes. If that line uses `<FG>`, you see the new colour right away.

```bash
file=$dir/replace.txt
if [[ -f $file ]]; then
    colours=$(sed 's/^<FG>[[:space:]]*:.*/<FG> : #cad3f5/' "$file") &&
        printf '%s\n' "$colours" > "$file"
fi
```

To keep the change, edit `CFG_REPLACE_TXT` in your config.
`com_util_build_replace_file` writes `replace.txt` at startup.

Module clicks use the same pipe. A click in the memory module prints
`@mem popup`, the launcher writes `popup` to the module's `in_mem` pipe, its
broker passes it to the worker, and the worker calls `mod_on_action popup`.

# Writing a module

Use Bash and the shared event loop for new modules. A module supplies collection,
state updates and rendering functions; the runtime handles waiting, signals,
FIFO writes and child-process cleanup. Start with the timer example below, or
use the streaming example when another program supplies the data.

## Reference: nolifebar-help

The reference lives in the source comments, `nolifebar-help` prints it. It is
installed beside `nolifebar-start`; in a checkout it is `bin/nolifebar-help`.

```bash
nolifebar-help network                # data, arguments, clicks and all settings
nolifebar-help network ~/my-bar.rc    # also what your config changes
nolifebar-help hooks                  # module hooks and their order
nolifebar-help com_                   # list of the library functions
nolifebar-help com_dzen2_draw_flags   # options of a library function
nolifebar-help ./mod_clock            # the same for your own module
nolifebar-help --check ./mod_clock    # every setting of it has a description
nolifebar-help --check                # the same for all shipped modules and functions
```

Without a config nothing is run. With a config the help runs it, its hooks and
the `mod_init*_vars` of the module, as the panel would, so pass only your own
config. Only `c_*` settings changed by the config hooks are listed, not what
`CFG_*` changes in the defaults. A module beside your config is found too, so describe your own settings the same way: a `#` comment on the line of a `c_*`
setting or above it, and a header which starts on the second line. Then run
`nolifebar-help --check ./mod_NAME`: it names every setting without a comment.

## Naming conventions

Modules call `com_*` functions and implement `mod_*` hooks. Module-specific
helpers use the filename without `mod_`, for example `nvidia_show_popup` and
`network_get_traffic`. Configuration hooks use `MOD_<NAME>_*`. Bar-wide
settings are `CFG_*`, module settings `c_*`, module state `g_<module>_*`.
Shared CAVA helpers use `shared_cava_*` and `g_shared_cava_*` in
`sc.functions`.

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

## Outside text

A window title, SSID, device name or command output is not markup. Escape it
before printing it in a dzen2 or lemonbar renderer, or it may change the panel
or add a click command:

```bash
mod_draw_dzen2() {
    local title=$g_sensor_sample
    com_util_escape_markup title    # the variable name, not "$title"
    printf '^fg(<FG>)%s^fg()\n' "$title"
}
```

The function changes the variable in place with the rules of the current
backend; with plain text it does nothing. Popups are always dzen2: there double
each `^` with `${title//^/^^}`.

## Module popups

See [popup](lib/nolifebar/popup) for the popup API, examples, click routing and
lifecycle documentation alongside its implementation. It is sourced by `functions`.

## A complete timer module

Save this as `mod_clock` beside your bar configuration and make it executable
with `chmod +x mod_clock`:

```bash
#!/usr/bin/env bash
# A clock. Data: none, renderers get no arguments.
source "${MODULE_CORE_DIR:-$(dirname "$0")}/module"

mod_init_vars() {
    c_format='%(%H:%M)T'    # Format of bash printf '%(...)T'
}

mod_draw_default() {
    printf "${c_format}\n" -1
}

mod_loop() {
    com_event_run 1000 timer
}

com_module_run
```

Check that its settings are described with `nolifebar-help --check ./mod_clock`.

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

For `CFG_BACKEND=dzen2`, the first defined renderer wins (CAVA also has frame
renderers, see below):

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
        fmt)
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
    printf '^ca(1, echo %s fmt)' "$MSG_SELF"
    printf "$g_clock_format" -1
    printf '^ca()\n'
}
```

`MSG_SELF` is `@` and the name under which the module runs, here `@clock`.
Use it in bindings, also in renderers defined in the config. For lemonbar the
binding is `%{A1:$MSG_SELF fmt:}`.

The text names the action, not the button: `com_msg_send clock fmt` does the
same as this click. The shipped modules take these texts:

| Text | Action | Modules |
| --- | --- | --- |
| `popup` | Open the popup | CPU, memory, network, GPU, battery, clock, UA alerts |
| `view` | Switch the view | CPU, network, GPU, disk |
| `fmt` | Switch the time format | clock |
| `vol` | Set or restore the volume | volume |
| `pause` | Pause or resume the spectrum | CAVA |

Name your own texts the same way, short and after the action.
The runtime calls `mod_on_action TEXT` and then renders from the current state.
Ignore texts which the module does not know, and treat the text as data. You do
not need a redraw flag, a background renderer or a direct FIFO write.

## A complete streaming module

For a program that emits a full snapshot on each line, save this as `mod_sensor`.
`sensor-program --stream` is a placeholder: replace it with your actual command,
or override `c_source` in `MOD_SENSOR_init_vars`.

```bash
#!/usr/bin/env bash
# The last line of a program.
# Data, read by renderers:
#   g_sensor_sample  the line; "waiting" before the first one
source "${MODULE_CORE_DIR:-$(dirname "$0")}/module"

mod_init_vars() {
    c_source=(sensor-program --stream)    # Command which prints one record per line
    g_sensor_sample=waiting
}

mod_collect() {
    exec "${c_source[@]}"
}

mod_on_data() {
    g_sensor_sample=$1
}

mod_draw_default() {
    local text=$g_sensor_sample
    com_util_escape_markup text    # outside text, see "Outside text"
    printf '%s\n' "$text"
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
collector starts. Dictionary keys may be any non-empty string; array indices
are decimal numbers. Encoding and decoding use Bash builtins
without per-frame pipes or temporary files.

## Callbacks and output rules

`nolifebar-help hooks` lists the hooks, `nolifebar-help com_event_run` the modes
of the event loop.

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
scales; SSID queries run `iwgetid` at startup and on connection changes; OpenVPN runs
`systemctl` for each service at startup and on every journal line of them. External streams and the Xft title formatter remain persistent.
Popups, volume commands and explicit CAVA start/stop are user actions with their
own process/I/O costs.

## Module renderer interfaces

All 16 shipped modules use the event loop.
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
`xprop -spy`; `nolifebar-help xmonad` lists the keys.

### What xmonad has to publish

The module does not talk to xmonad directly. It expects these root window
properties of type `UTF8_STRING`, written for example with `xmonadPropLog'` from
`XMonad.Hooks.StatusBar`. A missing property is the same as an empty one, so
publish only what you need:

| Property | Example | Empty when | Published by |
| --- | --- | --- | --- |
| `_XMONAD_LOG_LAYOUT` | `tall` | there is nothing to show | log hook |
| `_XMONAD_LOG_POSITION` | `2/7`: focused window / number of windows | the workspace is empty | log hook |
| `_XMONAD_LOG_HIDDEN` | `3`: windows the layout does not show | all are visible | log hook |
| `_XMONAD_LOG_FLOAT` | `1`: the focused window is floating | it is tiled | log hook |
| `_XMONAD_LOG_KEY_PREFIX` | `M-x`: prefix waiting for the next key | no submap is waiting | key binding |
| `_XMONAD_LOG_KEY_HINTS` | `t<TAB>Terminal<NEWLINE>g<TAB>Grid layout` | no submap is waiting | key binding |

`KEY_HINTS` has one line per key: the key, a tab and its description. Rules for
the last two properties:

- The log hook does not run while a submap waits for a key, so the key binding
  of the prefix publishes them itself.
- Write `KEY_HINTS` first and `KEY_PREFIX` second.
- Clear both before the action of the chosen key, and after the submap returns:
  it also returns when the user presses another key.
- Clear both in the startup hook. Otherwise a value left by the previous xmonad
  process stays on the bar.

A minimal working config is in [examples/xmonad.hs](share/nolifebar/examples/xmonad.hs),
installed as `$prefix/share/nolifebar/examples/xmonad.hs`; its `prefixMap` builds
the submap and the hints from one list. To see what xmonad publishes, run:

```bash
xprop -spy -root -notype _XMONAD_LOG_KEY_PREFIX _XMONAD_LOG_KEY_HINTS
```

### Key hints

While a prefix waits and has hints, a window with them covers the bar. With
dzen2 it is another dzen2, with lemonbar another lemonbar. Without `KEY_HINTS`
only the prefix is shown, after the layout.

All decoration is in the settings. This shows `M-x: t=Terminal / g=Grid layout`:

```bash
MOD_XMONAD_init_vars() {
    c_hints_prefix_fmt='%s: '       # printf format: the prefix
    c_hints_item_fmt='%s=%s'        # printf format: the key and its description
    c_hints_separator=' / '         # plain text between two items
    # c_hints_cmd=()                # no window, only the prefix
    # c_hints_cmd=(dzen2 -ta c -h 30 -y 30)   # another window
}
```

Formats take markup and theme colours, such as `^fg(<BAR3>)%s:^fg() ` for dzen2.
In a format `%` is written as `%%`, so lemonbar markup is `%%{F<BAR3>}%s%%{F-}`.
`c_hints_separator` is not a format and takes `%{F-}` as it is.

`c_hints_cmd` must read stdin, exit at its end and create an override-redirect
window (dzen2 without `-dock`, lemonbar with `-d`): xmonad does not map other
windows while a submap waits. By default it is `CFG_STATUS_BAR_CMD` without
`-dock` and `-p` for dzen2, and `com_lemonbar_start -d` for lemonbar.
The hints are one line; what does not fit the screen width is cut off.

With dzen2 a description equal to a layout name in `c_layout_icons`, such as
`grid`, is shown as the icon of this layout. Set `c_hints_layout_icons=0` to keep
the text. Lemonbar always shows the text.

For another order or a filter, replace the renderer. The arguments are escaped
already. A renderer for one backend is named `MOD_XMONAD_draw_hints_dzen2` or
`MOD_XMONAD_draw_hints_lemonbar`:

```bash
# Leave out keys without a description
MOD_XMONAD_draw_hints() {
    local i sep=''
    printf "$c_hints_prefix_fmt" "$1"
    for i in "${!g_xmonad_hint_keys[@]}"; do
        [[ -n ${g_xmonad_hint_descs[i]} ]] || continue
        printf '%s' "$sep"
        printf "$c_hints_item_fmt" "${g_xmonad_hint_keys[i]}" "${g_xmonad_hint_descs[i]}"
        sep=$c_hints_separator
    done
    printf '\n'
}
```

### Layout icon and clicks

`c_layout_icons` maps a layout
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
string to disable it; without `xmonadctl` the state is shown but not clickable.
The settings are `c_layout_click_cmd` and `c_layout_wheel_{up,down}_cmd`.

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
