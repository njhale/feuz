enum Skill {
    static let markdown = #"""
    ---
    name: feuz
    description: Show named countdown bars that float above all windows on the user's Mac, using the `feuz` CLI. Use when the user asks for a timer, countdown, or reminder ("in 10 minutes", "at 3pm"), a pomodoro or break timer, or a visible countdown for something they are waiting on. Also use to list, remove, reorder, or move existing bars.
    ---

    # feuz: floating countdown bars

    `feuz` draws each countdown as a colored, named bar stacked in a corner of the
    user's screen, above every window. The bar empties as time runs out, chiming and
    its color burning toward red at each quarter. At zero it keeps ringing until the
    user clicks it, and stays on screen until they click Done (or it's removed). The user can drag the stack anywhere and
    also starts bars from the Feuz menu bar item; those show up in `feuz list` too.
    Commands return immediately; nothing needs to wait or poll.

    ## Start a bar

    ```bash
    feuz start 25m "Deep work"
    feuz start 90s Tea --color green
    feuz start @15:30 "Standup" --sound Hero
    feuz start 10m "Check the deploy"
    feuz start 45m "Laundry" --silent --top
    ```

    - Durations: `90s`, `5m`, `1h30m`, `1.5h`, `4:30` (m:ss), `1:00:00`, `@14:30` or
      `@3pm` (until a time of day). A bare number means minutes; prefer explicit units.
    - The duration can come before or after the name. Quote names with spaces.
    - Starting a bar with an existing name restarts it in place.
    - Options: `--color` (`blue`, `pink`, `green`, `orange`, `purple`, `cyan`,
      `yellow`, `red`, `mint`, `indigo`, `gray`, or `#rrggbb`; picked automatically
      if omitted), `--sound <name|file|none>` (defaults to the sound the user picked
      in the menu bar; `feuz sounds` lists names), `--silent`, `--top` (insert at the
      top instead of the bottom).

    ## Inspect, remove, reorder

    ```bash
    feuz list                 # human-readable, top to bottom
    feuz list --json          # position, id, name, color, duration_seconds, remaining_seconds, ends_at, done, paused, sound
    feuz rm Tea               # remove by name (case-insensitive, unique prefix ok) or position (1 = top)
    feuz rm 2 "Deep work"     # several at once
    feuz clear                # remove every bar
    feuz clear --done         # remove only finished bars
    feuz pause Tea            # freeze a bar; `feuz resume Tea` continues it
    feuz history              # every timer started, grouped by day, newest first (--json for data)
    feuz move Tea top         # top | bottom | up | down | <position>
    feuz position bottom-right   # snap to a corner: top-left | top | top-right | bottom-left | bottom | bottom-right
    ```

    ## Guidelines

    - Give every bar a short, specific name (2 to 4 words). It is the only label
      the user sees.
    - Only start bars the user asked for, and only remove or reorder bars you
      started unless the user asks otherwise. Check `feuz list` first if unsure.
    - Don't run `feuz position` unless asked; it discards the spot the user dragged
      the bars to.
    - A finished bar rings until the user clicks it, so don't remove one the user
      hasn't seen unless they ask; `feuz clear --done` dismisses all finished bars.
    - To redo a past timer ("same as yesterday's standup"), find it with
      `feuz history` and start it again with the same name and duration.
    - Use `--silent` if the user asked for no sound.
    - After starting a bar, tell the user its name and when it ends (the command
      prints both).

    ## Troubleshooting

    - `command not found`: feuz is not installed; tell the user to run
      `make install` in the feuz repository.
    - feuz stores state in `~/Library/Application Support/feuz` (override with
      `FEUZ_HOME`) and opens an overlay window. If a sandboxed shell fails with
      "Operation not permitted" or reports that the overlay did not start, rerun the
      same command outside the sandbox.
    """#
}
