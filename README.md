# feuz

<img src="docs/demo.gif" width="380" alt="Starting a timer from the CLI: a Tea bar appears under two others, chimes and burns from green to ember through its quarters, counts down, then rings until Done is clicked">

Named countdown bars that float above every window on macOS. Each bar burns
down: at every quarter it chimes (once, twice, then three times), its color
burns a step from its own color toward ember red, and it gives a soft pulse; the
last quarter pulses harder, sends out a ring, and sets stripes drifting through
what's left. At zero it fills in ember red and keeps ringing with a breathing
glow: click the bar to silence it, and **Done** to dismiss it.

Bars are half see-through. Each shows the percentage of its time used in the
middle and, on the right, when it will go off, switching to a countdown for the
last quarter. Hover one for the time left and buttons to restart, pause, or
remove it; Space pauses it, and + and - resize every bar. Drag the stack anywhere on screen. Start timers
from the menu bar, a quick panel (⌃⇧⌘T), or the CLI, and an agent skill teaches
coding agents to use it.

## Install

Requires macOS 13+ and Xcode 16+ (or a Swift 6 toolchain).

```bash
make install
```

This builds `Feuz.app` into `~/Applications`, links the CLI at
`~/.local/bin/feuz` to the binary inside it, installs the agent skill to
`~/.claude/skills/feuz/SKILL.md`, and opens the app. Override with
`make install APPDIR=/Applications PREFIX=/usr/local SKILLS_DIR=~/somewhere/skills`.

On macOS 26, if the dynamite doesn't appear in the menu bar, allow Feuz under
System Settings › Menu Bar.

## Menu bar

The menu bar item shows the next countdown to finish and lists every bar, each
with Restart, Pause or Resume, Move to Top, and Remove. From the menu you can also:

- open **New Timer…** (or press ⌃⇧⌘T anywhere): a bar appears and you type
  straight into it. Type a name and press Return, then a duration and Return,
  then drag the color slider (it starts on a random color) or just press Return
  to start. Escape steps back.
- clear finished or all bars, and snap the stack to a corner
- toggle **History** (or press ⌃⇧⌘H anywhere): it opens right under the bars
  (or above, if they grow up from the bottom) with every timer you've started,
  by day, newest first, on a timeline, each with a button to start it again
- set how opaque bars are when the mouse isn't over them (50% by default)
- pick the default alert sound, hide the countdown, and turn on Open at Login

## Use

```bash
feuz start 25m "Deep work"            # duration first or last
feuz start Tea 4m --color green
feuz start @15:30 Standup --sound Hero
feuz list                             # or: feuz list --json
feuz move Tea top                     # top | bottom | up | down | <position>
feuz rm Tea                           # by name, unique prefix, or position
feuz clear                            # or: feuz clear --done
feuz pause Tea                        # feuz resume Tea to continue
feuz history                          # every timer started, by day; or --json
feuz position bottom-right            # snap back to a corner after dragging
```

Drag any bar to move the whole stack; the spot is remembered. Dropped in the
top half of a screen, the stack grows downward; in the bottom half, upward.

Durations: `90s`, `5m`, `1h30m`, `1.5h`, `4:30`, `1:00:00`, `@14:30`, `@3pm`. A
bare number means minutes. Starting a bar with an existing name restarts it.
`feuz colors` and `feuz sounds` list the options; `--sound` also takes a file
path or `none`, and `--silent` turns the sound off. Without either, bars use the
alert sound picked in the menu bar (Glass by default).

## How it works

The CLI writes the bars to `~/Library/Application Support/feuz/board.json`
(override the directory with `FEUZ_HOME`) and starts a background overlay
process if one isn't running. The overlay watches that file, draws the bars in a
floating window that never takes focus, and plays the chimes and rings.
Finished bars stay until dismissed. The bars' motion runs in Core Animation, so
the overlay itself sits near idle while they count down. When Feuz.app is running, the app is that
overlay and stays in the menu bar; a CLI-only build exits on its own after a
minute with no bars. `feuz quit` stops either.

## Agent skill

`feuz skill install [--dir DIR]` writes `DIR/feuz/SKILL.md` (default
`~/.claude/skills`); `feuz skill show` prints it. Agents running in a sandboxed
shell need write access to the state directory and permission to open a window,
so the skill tells them to retry outside the sandbox if a command fails there.

## Develop

```bash
make test       # unit tests
make app        # build .build/Feuz.app
make preview    # render the bars, burn-down colors, icon, New Timer panel, and history to PNGs
make demo       # render docs/demo.gif (needs ffmpeg)
```
