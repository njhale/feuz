# feuz

Named countdown bars that float above every window on macOS. Each bar empties as
time runs out; at zero it glows, shows a checkmark, and plays an alert sound,
then fades away. Drag the stack anywhere on screen. Everything else is driven
from the CLI, and an agent skill teaches coding agents to use it.

## Install

Requires macOS 13+ and Xcode (or the Swift toolchain).

```bash
make install
```

This builds a release binary, copies it to `~/.local/bin/feuz`, and installs the
agent skill to `~/.claude/skills/feuz/SKILL.md`. Override with
`make install PREFIX=/usr/local SKILLS_DIR=~/somewhere/skills`.

## Use

```bash
feuz start 25m "Deep work"            # duration first or last
feuz start Tea 4m --color green
feuz start @15:30 Standup --sound Hero
feuz start 10m "Check deploy" --sticky   # stays after finishing until removed
feuz list                             # or: feuz list --json
feuz move Tea top                     # top | bottom | up | down | <position>
feuz rm Tea                           # by name, unique prefix, or position
feuz clear                            # or: feuz clear --done
feuz position bottom-right            # snap back to a corner after dragging
```

Drag any bar to move the whole stack; the spot is remembered. Dropped in the
top half of a screen, the stack grows downward; in the bottom half, upward.

Durations: `90s`, `5m`, `1h30m`, `1.5h`, `4:30`, `1:00:00`, `@14:30`, `@3pm`. A
bare number means minutes. Starting a bar with an existing name restarts it.
`feuz colors` and `feuz sounds` list the options; `--sound` also takes a file
path or `none`, and `--silent` turns the sound off.

## How it works

The CLI writes the bars to `~/Library/Application Support/feuz/board.json`
(override the directory with `FEUZ_HOME`) and starts a background overlay
process if one isn't running. The overlay watches that file, draws the bars in a
floating window that never takes focus, plays the finish effect, and removes
finished bars after a few seconds. It exits on its own after a minute with no bars; `feuz quit` stops
it sooner.

## Agent skill

`feuz skill install [--dir DIR]` writes `DIR/feuz/SKILL.md` (default
`~/.claude/skills`); `feuz skill show` prints it. Agents running in a sandboxed
shell need write access to the state directory and permission to open a window,
so the skill tells them to retry outside the sandbox if a command fails there.

## Develop

```bash
make test       # unit tests
make preview    # render sample bars to feuz-preview.png
```
