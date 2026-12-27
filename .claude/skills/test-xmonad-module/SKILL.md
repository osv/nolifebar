---
name: test-xmonad-module
description: Test the nolifebar xmonad module (mod_xmonad) end to end with a real xmonad, dzen2 and mouse/keyboard events on a private X server. Use after any change to lib/nolifebar/mod_xmonad, share/nolifebar/examples/xmonad.hs, the layout icons in share/nolifebar/xmonad, or to the event API/broker when it can affect this module; also when the user asks to test or check xmonad, layout icons, xmonadctl clicks, wheel switching or the key prefix in the bar ("протестируй xmonad", "проверь модуль xmonad", "клики не работают").
---

# Testing mod_xmonad

Unit tests use stubs for `xprop` and `xmonadctl`, so they cannot catch problems in
the real chain xmonad → root properties → xprop → module → dzen2 → xmonadctl.
Run both levels.

## 1. Unit tests

    make test

The module's own tests are `test_xmonad_*` in `test/03-modules.spec.bash` and
`test/06-module-broker.spec.bash`. When behaviour changes, update them too.

## 2. Live test

    bash .claude/skills/test-xmonad-module/scripts/e2e.bash [output-dir]

Give an output directory in the scratchpad if there is one. It takes about 20 seconds
plus the build. The script installs the checkout to a temporary prefix,
compiles the shipped `examples/xmonad.hs`, starts the bar **before** xmonad on a
private Xvfb, then checks windows, wheel up/down, left click, the `M-x` prefix,
the final frame, syscalls during 50 updates and child cleanup. Exit status:
0 passed, 1 failed checks, 2 could not run (missing tool, build error).

Then look at `shot*.png` in the output directory with Read: properties can be right
while the icon is missing or badly drawn, and only the picture shows that.

If the change adds a property, layout or mouse action, extend the script and the
example with it; otherwise a green run says nothing about the new behaviour.

## Keep the user's session safe

Never drive the user's display: no `xdotool`, `xmonadctl` or `xprop -set`
without the private `DISPLAY`, since that switches layouts under their hands.
Reading with `xprop -root` is fine. Stop only processes the test started.

## Known traps

- **dzen2 builds differ.** Some ignore `^p(;Y)` without X. To test another build,
  put it first in `PATH`; compare the `shot*-all.png` pictures for overlaps.
- **xprop started before the property exists** prints `no such atom` and never
  reports it later. The module's `-f NAME 8u` creates the atom; keep it.
- **Bar without `-dock`**: windows cover it and clicks silently go to them.
- **Xvfb without `-noreset`** forgets atoms when its last client disconnects.
- **strace cannot attach** to a running process here (`ptrace_scope=1`), so the
  script starts the module under strace as a child.
- **No ghc in PATH**: the script searches the Nix store for one with
  xmonad-contrib. Otherwise set `XMONAD_GHC=/path/to/ghc`.
- `Mirror`/custom layouts of the user's own config are not covered: the test runs
  the example, not nixos-config.

## Report

State the unit and live results with counts, what the screenshots show, and what was not
tested (usually the user's own xmonad config and `nix build`). For a failure, quote the
`FAIL` line and the relevant log from the output directory.
