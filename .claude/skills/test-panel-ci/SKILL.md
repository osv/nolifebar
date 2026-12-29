---
name: test-panel-ci
description: Run, extend and debug the nolifebar panel screenshot tests (test/visual, recorded module data, expected pictures), the flake check and the GitHub Actions workflow. Use after changing a renderer, drawing function, theme, cfg-top-bar.rc, cfg-lemonbar.rc, the broker/multiplexer/replacer/launcher, flake.nix or the dzen2 revision; when adding a module or changing its snapshot fields; when `make test-visual`, `nix flake check` or CI fails, is flaky or did not start; and when editing .github/workflows. Also for requests like "протестируй панель", "e2e", "сними данные модуля", "обнови эталон/скриншот", "почему упал CI", "action не запустился", "обнови ci", "кеш nix".
---

# Panel e2e tests and CI

Commands, scenarios and the data format are documented in `test/README.md`
("Panel screenshots"); read it before touching `test/visual/`. This skill holds
the workflow and the traps. For real xmonad, dzen2 clicks and layout icons use
the `test-xmonad-module` skill instead.

## Which check answers which question

| Question | Check | Does not cover |
| --- | --- | --- |
| Module logic, collectors, broker, launcher | `make test` | the picture; dzen2 and lemonbar never run |
| Do the two panels look right? | `make test-visual` | collectors (replaced by recorded data), popups, dzen2 clicks |
| Do lemonbar clicks reach the modules? | `make test-visual SCENARIOS=lemonbar-clicks` | dzen2; blocks it does not click |
| Does the installed Nix package work? | `nix flake check -L` | same as `make test-visual`; verified on x86_64 only |
| Will the CI `build` job pass? | `scripts/ubuntu-check.bash` | Nix |
| What did CI do? | `scripts/ci-status.bash --wait` | |

`make test` passing says nothing about appearance: a lost 2px offset went
unnoticed until these screenshots existed.

## Scenarios

Names are `<program>-<scenario>`: `dzen2` or `lemonbar` with `normal`, `alert`
or `no-data`, plus `lemonbar-clicks`. `SCENARIOS=lemonbar-alert` runs one,
`SCENARIOS=alert` runs it for both programs, `SCENARIOS=lemonbar` runs all of
lemonbar. Expected pictures are `test/visual/expected/<name>.png`.

`lemonbar-clicks` (`test/visual/clicks.bash`) has no picture and is skipped on
update. It clicks the real lemonbar with xdotool, records the commands with
stubs and checks that lemonbar shows the last frame of a burst.

`docs/images/` holds the `normal` and `alert` pictures cut into rows for
README.md. `update` regenerates them; after a change of the panel layout look at
them too, no row may end inside a block.

## A visual test failed

1. Look at `test/visual/out/<scenario>.actual.png`, `.expected.png` and
   `.diff.png` with Read, and read `<scenario>.log.txt`. The strip is 2560x40; crop
   and enlarge it, or small shifts are invisible:
   `magick in.png -crop 1280x32 +repage -append -scale 150% out.png`
2. Decide whether the change was intended. If not, fix the code. dzen2 rendering
   bugs belong in the fork (github.com/osv/dzen), not in a config workaround.
   Our lemonbar patch is `nix/lemonbar-xft-emoji.patch`.
3. Intended: `make test-visual-update`, look at the new pictures, and say in the
   commit what changed visibly. Updating without looking turns the test off.

Same picture locally but not in the sandbox means the host leaked in. Compare
fonts and environment first: `makeFontsConf` once pulled in the host's
`/etc/fonts`, so the flake has its own fonts.conf.

## New module or changed snapshot

1. `git add` new files: flakes do not see untracked files.
2. `make snapshot-record` records only modules without data;
   `make snapshot-record MODULES=name` replaces one. Leave the others alone, so
   the diff shows only what changed.
3. No hardware for it? Write the file by hand and start it with `# synthetic`.
4. Read the recorded file for private data (names, addresses, SSIDs). Extend
   `visual_sanitize` in `test/visual/panel.rc` when the module exposes some.
5. Add its alarming state to `data/alert/`, then update the pictures.
6. `no-data` must work as well: the first frame can precede any data. The NVIDIA
   renderer divided by an empty value there and the module stopped for good.

The snapshot should hold values, not markup. If a data file contains `^fg(` or
`^r(`, the collector is drawing, and the test no longer covers that renderer.
(`xtitle` is the exception: its collector picks fonts.)

## Prove that a new test can fail

A test that has never failed proves little. Break the thing on purpose and expect
a failure. Override a renderer in a config instead of editing the module:

```bash
cat > "$SCRATCH/broken.rc" <<EOF
source "$PWD/lib/nolifebar/cfg-top-bar.rc"
MOD_XKBD_draw_dzen2() { echo broken; }
EOF
VISUAL_CONFIG="$SCRATCH/broken.rc" VISUAL_RESULTS="$SCRATCH/out" nix run .#test-visual -- check dzen2-normal
```

With `VISUAL_CONFIG` name the program, or the other one reads your config too.
For the clicks, draw the keyboard block without its click command:

```bash
cat > "$SCRATCH/noclick.rc" <<EOF
source "$PWD/lib/nolifebar/cfg-lemonbar.rc"
MOD_XKBD_draw_lemonbar() { echo Eng; }
EOF
VISUAL_CONFIG="$SCRATCH/noclick.rc" VISUAL_RESULTS="$SCRATCH/out" nix run .#test-visual -- check lemonbar-clicks
```

Then repeat the unbroken test 10-15 times: one green run does not show stability.

## CI

`.github/workflows/build-and-test.yml` runs on every pushed branch. The `if:` on
the jobs skips pull requests from this repository, already covered by the push.

- `build`: apt packages, `make`, `make check` on Ubuntu.
- `visual`: `nix flake check -L`; on failure it uploads `test/visual/out/` as the
  `visual-test` artifact. `/nix` is cached under a key made from `flake.lock` and
  `flake.nix`; branches can read their own cache and the one from `main`.

After a push, run `scripts/ci-status.bash --wait`. It reports jobs, steps, timings
and caches, and works without `gh` login. Job logs do need a login, so:

- **`build` failed**: reproduce with `scripts/ubuntu-check.bash`. Use
  `-t test-05-launcher -f crash_clears -n 25` to repeat one scenario, and
  `-r <old commit>` to learn whether the branch caused it.
- **`visual` failed**: run `nix flake check -L` locally; it is the same sandbox.
- **Nothing started**: compare the event and branch with `on:` first.

Treat a random failure as a bug until its cause is known, rather than raising a
timeout or rerunning. The "flaky" launcher test was the replacer hiding the last of
two frames read together, which also affected the real panel. `make check` stops at
the first failing suite, so rerun everything after a fix.

When editing the workflow, check the current major versions of the actions
instead of recalling them, and lint with `nix shell nixpkgs#actionlint -c actionlint`.
To show that a cache works you need two runs: the first saves, the second restores.

## Keep the user's session safe

- The launcher uses `/tmp/nolifebar--<config name>` and clears it on exit. A test
  panel named `cfg-top-bar.rc` would destroy the live panel's FIFOs; `run.bash`
  generates unique names.
- Stop only processes and containers the test started, never by a name pattern.
- `make dist` overwrites `nolifebar-status-bar-1.0.tar.gz` in the checkout. Run it
  in a copy.
- Pushing and opening pull requests are the user's decision; ask unless told.

## Shell traps seen here

- The interactive shell is zsh: `$c:lib` applies a modifier and `$args` is not
  split into words. Put anything nontrivial into a bash script.
- Without `LANG=C.UTF-8` bash cuts Cyrillic by bytes and a keyboard test fails.
  GitHub runners set it, plain containers do not.
- Reseeding: `RANDOM=42` does not carry into a pipeline's subshell. Generate
  comparison input once, into a file.
- Read the panel log before stopping the panel; shutdown itself logs errors.
