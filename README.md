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

The launcher requires `setsid` and `flock` (util-linux) to manage module processes
and serialize concurrent redraws. When a module exits, its value is cleared and
its child processes are stopped. Failed modules are logged and are not restarted
automatically, including when required executables are missing. Other modules
continue running.

Run `make test` to check the shared functions, replacement engine, modules,
FIFO transport and launcher. The regression tests require Python 3 and use mock
collectors and a mock backend; they do not require an X11 session.

# Module Definition and Life Cycle

Below is example for module called `mod_time` with `CFG_BACKEND=dzen2`:

Each module must source `functions` first, then the config file (`$RESOURCE_FILE`)
to apply the configuration.
The prefix `MOD_*` is used for config functions related to certain modules.

Each module must call `mod_run` at the end, which will:

1. Call the next functions if they are defined in the following sequence:

| Function                   | Where It Must Be Defined |
|----------------------------|--------------------------|
| `mod_init_vars`            | Module                   |
| `mod_init_dzen2_vars`      | Module                   |
| `MOD_TIME_init_vars`       | Config file              |
| `MOD_TIME_init_dzen2_vars` | Config file              |
| `mod_init_draw`            | Module                   |
| `mod_init_dzen2_draw`      | Module                   |
| `MOD_TIME_init_draw`       | Config file              |
| `MOD_TIME_init_dzen2_draw` | Config file              |

2. Use first exist draw function for `mod_draw`:

| Function              | Where It Must Be Defined |
|-----------------------|--------------------------|
| `MOD_TIME_draw_dzen2` | Config file              |
| `MOD_TIME_draw`       | Config file              |
| `mod_draw_dzen2`      | Module                   |
| `mod_draw_default`    | Module                   |

3. Call `mod_loop` that must call `mod_draw` for draw.

The module writes complete newline-terminated records to `$FIFO_FILE`; stdout
outside rendering is a log. A blank record clears the module's value. Keep each
record and the composed bar below 64 KiB. Incomplete records are buffered, and
oversized records are discarded. Every signal emitted by a click binding must
have a handler in the owning module process.

When a signal handler and the main loop can both publish a frame, use
`mod_write mod_draw` (or `mod_write update_function`) in both paths to serialize
their FIFO writes. Existing draw arguments are passed through unchanged.

Example of minimal `time` module:

``` sh
: "${MODULE_CORE_DIR:=$(dirname $0)}"
source "$MODULE_CORE_DIR/functions"
[ -f "$RESOURCE_FILE" ] && source "$RESOURCE_FILE"

mod_init_vars() {
    format="%(%H:%M)T"
}

mod_draw_default() {
    printf "${format}\n" -1
}

mod_loop() {
    while true; do
        mod_draw > "$FIFO_FILE"
        sleep 1
    done
}

mod_run
```

Example of config file

``` sh
MOD_TIME_init_vars() {
    format="Time: %(%H:%M)T"
}
```

# Debugging

## Debug the Pipe Data Sent to the Backend (dzen2) Application

Print colored text lines sent to the backend:

    DEBUG=true ./bin/nolifebar-start  ./lib/nolifebar/cfg-top-bar.rc

## Debug Backend (dzen2) Application FPS

You can check how many text lines per second are sent via the pipe to the backend application:

    DEBUG_FPS=true ./bin/nolifebar-start  ./lib/nolifebar/cfg-top-bar.rc

## Check for No Forks

I am trying to avoid forking for X seconds to fetch data. I attempt to listen for events or use an interval flag if the program supports it (e.g., `ping -i X`). You can use `strace` to ensure no new forks occur after initialization:

    strace -f -e trace=fork -c ./bin/nolifebar-start  ./lib/nolifebar/cfg-top-bar.rc
