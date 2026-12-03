import Foundation

public enum FeuzCLI {
    static let version = "0.2.0"

    public static func main(_ argv: [String]) -> Int32 {
        do {
            try run(argv)
            return 0
        } catch {
            FileHandle.standardError.write(Data("feuz: \(error)\n".utf8))
            return 1
        }
    }

    static func run(_ argv: [String]) throws {
        // Older macOS versions pass a -psn_ argument when launching an app from Finder.
        guard let command = argv.first(where: { !$0.hasPrefix("-psn") }) else {
            // Launched as Feuz.app (Finder, Spotlight, login item) rather than from a shell.
            if CommandLine.arguments[0].contains(".app/Contents/MacOS/") {
                MainActor.assumeIsolated { OverlayController(persistent: true, interactive: true).run() }
            }
            print(usage)
            return
        }
        let rest = Array(argv.dropFirst())
        if rest.contains("--help") || rest.contains("-h") {
            print(usage)
            return
        }
        switch command {
        case "start", "add", "new": try start(rest)
        case "list", "ls": try list(rest)
        case "rm", "remove", "stop", "delete": try remove(rest)
        case "clear": try clear(rest)
        case "pause": try pause(rest, true)
        case "resume", "unpause": try pause(rest, false)
        case "history": try history(rest)
        case "move", "mv": try move(rest)
        case "position", "pos": try position(rest)
        case "colors", "colours": colors()
        case "sounds": sounds()
        case "skill": try skill(rest)
        case "quit": quit()
        case "overlay":
            // The installed app stays in the menu bar; a dev build exits once it's idle.
            let persistent = OverlayProcess.isBundled || rest.contains("--stay")
            MainActor.assumeIsolated { OverlayController(persistent: persistent, interactive: false).run() }
        case "_render": try MainActor.assumeIsolated { try Snapshot.render(to: rest.first ?? "feuz.png", what: rest.dropFirst().first ?? "bars") }
        case "_icon": try MainActor.assumeIsolated { try Icons.writeIconset(to: URL(fileURLWithPath: rest.first ?? "AppIcon.iconset")) }
        case "help", "-h", "--help": print(usage)
        case "version", "--version", "-v": print("feuz \(version)")
        default: throw FeuzError("unknown command \"\(command)\" (see `feuz help`)")
        }
    }

    // MARK: - Commands

    // start adds a bar, or restarts the bar with the same name in place, then makes sure the overlay
    // is running to show it.
    private static func start(_ argv: [String]) throws {
        let args = try Args(argv, values: ["color", "sound"], flags: ["silent", "top"], short: ["c": "color", "s": "sound"])
        var words = args.positional
        let now = Date()

        // Take the duration from either end so both `start 5m Tea` and `start Tea 5m` work.
        // The rest of the words, unquoted or not, make up the name.
        var duration: TimeInterval?
        if words.count > 1, let d = parseDuration(words[0], now: now) {
            duration = d
            words.removeFirst()
        } else if words.count > 1, let d = parseDuration(words[words.count - 1], now: now) {
            duration = d
            words.removeLast()
        } else if words.count == 1, parseDuration(words[0], now: now) != nil {
            throw FeuzError("give the bar a name: feuz start \(words[0]) <name>")
        }
        guard !words.isEmpty else { throw FeuzError("usage: feuz start <duration> <name>") }
        guard let duration else {
            throw FeuzError("no duration in \"\(words.joined(separator: " "))\" (try 5m, 90s, 1h30m, 4:30, @15:00)")
        }

        let name = words.joined(separator: " ")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw FeuzError("the bar needs a name") }

        let color = try args.values["color"].map { input -> String in
            guard let color = Palette.normalize(input) else {
                throw FeuzError("unknown color \"\(input)\" (see `feuz colors`, or use #rrggbb)")
            }
            return color
        }
        let sound: String?
        if args.flags.contains("silent") {
            sound = nil
        } else if let requested = args.values["sound"] {
            sound = try Sounds.resolve(requested)
        } else {
            sound = Timers.defaultSound()
        }

        let (bar, restarted) = try Timers.start(
            name: name, duration: duration, color: color, sound: sound, top: args.flags.contains("top"), now: now
        )
        try OverlayProcess.ensureRunning()
        print("\(restarted ? "restarted" : "started") \"\(bar.name)\" · \(formatClock(duration)) · ends \(formatEnd(bar.end, now: now))")
    }

    private static func list(_ argv: [String]) throws {
        let args = try Args(argv, flags: ["json"])
        let board = Store.read()
        let now = Date()
        if args.flags.contains("json") {
            let items = board.bars.enumerated().map { ListItem(position: $0.offset + 1, bar: $0.element, now: now) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.dateEncodingStrategy = .iso8601
            print(String(decoding: try encoder.encode(items), as: UTF8.self))
            return
        }
        guard !board.bars.isEmpty else {
            print("no bars")
            return
        }
        let nameWidth = min(28, board.bars.map(\.name.count).max() ?? 0)
        for (i, bar) in board.bars.enumerated() {
            let done = bar.isDone(at: now)
            let name = bar.name.count > nameWidth ? String(bar.name.prefix(nameWidth - 1)) + "…" : bar.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            let time = done ? "done" : formatClock(bar.remaining(at: now))
            var tags = [bar.color]
            if bar.isPaused { tags.append("paused") }
            if bar.sound == nil { tags.append("silent") }
            let position = String(i + 1).leftPad(2)
            print("\(position)  \(name)  \(Term.meter(bar.fraction(at: now), color: bar.color))  \(time.leftPad(8))  \(Term.dim(tags.joined(separator: " ")))")
        }
    }

    private static func remove(_ argv: [String]) throws {
        let args = try Args(argv, flags: ["all"])
        if args.flags.contains("all") {
            return try clear([])
        }
        guard !args.positional.isEmpty else { throw FeuzError("usage: feuz rm <bar>... (name or position)") }
        let removed = try Store.update { board -> [String] in
            // Resolve everything before removing anything so positions don't shift underneath us.
            let ids = Set(try resolve(args.positional, in: board).map { board.bars[$0].id })
            let names = board.bars.filter { ids.contains($0.id) }.map(\.name)
            board.bars.removeAll { ids.contains($0.id) }
            return names
        }
        print("removed " + removed.map { "\"\($0)\"" }.joined(separator: ", "))
    }

    // resolve turns bar references into indices. `rm Deep work` should find "Deep work" rather than
    // look for "Deep" and "work", so several words that together name a bar count as one reference.
    private static func resolve(_ refs: [String], in board: Board) throws -> [Int] {
        let joined = refs.joined(separator: " ")
        if refs.count > 1, let i = board.bars.firstIndex(where: { $0.name.caseInsensitiveCompare(joined) == .orderedSame }) {
            return [i]
        }
        return try refs.map { try board.index(of: $0) }
    }

    // pause pauses or resumes bars by name or position. Finished bars are skipped.
    private static func pause(_ argv: [String], _ paused: Bool) throws {
        let args = try Args(argv)
        let verb = paused ? "pause" : "resume"
        guard !args.positional.isEmpty else { throw FeuzError("usage: feuz \(verb) <bar>... (name or position)") }
        let board = Store.read()
        let bars = try resolve(args.positional, in: board).map { board.bars[$0] }
        for bar in bars {
            guard try Timers.pause(id: bar.id, paused) != nil else {
                print("\"\(bar.name)\" is already done")
                continue
            }
            print("\(paused ? "paused" : "resumed") \"\(bar.name)\" · \(formatClock(bar.remaining(at: Date()))) left")
        }
    }

    // history prints every timer started, grouped by day with the newest first, or the raw entries as JSON.
    private static func history(_ argv: [String]) throws {
        let args = try Args(argv, flags: ["json"])
        let entries = History.read()
        if args.flags.contains("json") {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.dateEncodingStrategy = .iso8601
            print(String(decoding: try encoder.encode(entries), as: UTF8.self))
            return
        }
        guard !entries.isEmpty else {
            print("no timers yet")
            return
        }
        for (i, day) in History.days(entries).enumerated() {
            print((i == 0 ? "" : "\n") + History.dayTitle(day.day))
            for entry in day.entries {
                let time = entry.startedAt.formatted(date: .omitted, time: .shortened)
                print("  \(time.leftPad(8))  \(entry.name)  \(Term.dim(formatSpan(entry.duration)))")
            }
        }
    }

    private static func clear(_ argv: [String]) throws {
        let args = try Args(argv, flags: ["done"])
        let count = try Timers.clear(onlyDone: args.flags.contains("done"))
        print("removed \(count) bar\(count == 1 ? "" : "s")")
    }

    private static func move(_ argv: [String]) throws {
        let args = try Args(argv)
        guard args.positional.count >= 2, let last = args.positional.last else {
            throw FeuzError("usage: feuz move <bar> <top|bottom|up|down|N>")
        }
        guard let destination = Destination(last) else {
            throw FeuzError("\"\(last)\" is not a destination (use top, bottom, up, down, or a position)")
        }
        let ref = args.positional.dropLast().joined(separator: " ")
        let order = try Store.update { board -> [String] in
            board.move(try board.index(of: ref), to: destination)
            return board.bars.map(\.name)
        }
        try OverlayProcess.ensureRunning()
        print(order.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "   "))
    }

    private static func position(_ argv: [String]) throws {
        let args = try Args(argv)
        let choices = Anchor.allCases.map(\.rawValue).joined(separator: ", ")
        guard let word = args.positional.first else {
            let board = Store.read()
            let current = board.placement == nil ? board.anchor.rawValue : "custom (dragged)"
            print("\(current)  (choices: \(choices))")
            return
        }
        guard let anchor = Anchor(loose: word) else { throw FeuzError("unknown position \"\(word)\" (choices: \(choices))") }
        // Choosing a corner also forgets any spot the user dragged the bars to.
        let hasBars = try Store.update { board -> Bool in
            board.anchor = anchor
            board.placement = nil
            return !board.bars.isEmpty
        }
        if hasBars {
            try OverlayProcess.ensureRunning()
        }
        print("bars now appear at \(anchor.rawValue)")
    }

    private static func colors() {
        for color in Palette.colors {
            print("\(Term.paint("██", color: color.name))  \(color.name.padding(toLength: 7, withPad: " ", startingAt: 0)) \(Term.dim(color.hex))")
        }
        print(Term.dim("…or any #rrggbb"))
    }

    private static func sounds() {
        let current = Store.read().settings.sound
        for name in Sounds.available() {
            print(name == current ? "\(name) \(Term.dim("(default)"))" : name)
        }
        print(Term.dim("…or a path to a sound file, or none"))
    }

    private static func skill(_ argv: [String]) throws {
        let args = try Args(argv, values: ["dir"])
        switch args.positional.first ?? "" {
        case "install":
            let base = args.values["dir"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills", isDirectory: true)
            let target = base.appendingPathComponent("feuz", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                try Skill.markdown.write(to: target.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            } catch {
                throw FeuzError("cannot write the skill to \(target.path): \(error.localizedDescription)")
            }
            print("installed skill at \(target.appendingPathComponent("SKILL.md").path)")
        case "show", "print":
            print(Skill.markdown, terminator: "")
        default:
            throw FeuzError("usage: feuz skill install [--dir <skills dir>] | feuz skill show")
        }
    }

    private static func quit() {
        print(OverlayProcess.stop() ? "overlay stopped" : "overlay is not running")
    }

    static let usage = """
    feuz — floating countdown bars for macOS

    USAGE
      feuz start <duration> <name> [options]   start (or restart) a named countdown
          -c, --color <color>    \(Palette.colors.map(\.name).joined(separator: ", ")), or #rrggbb
          -s, --sound <sound>    alert sound (see `feuz sounds`), a sound file, or none (default: set in the menu bar, else \(Sounds.defaultName))
              --silent           no sound
              --top              put the bar at the top of the stack
      feuz list [--json]                       show bars, top to bottom
      feuz rm <bar>...                         remove bars
      feuz clear [--done]                      remove all bars, or only finished ones
      feuz pause <bar>...                      pause bars (feuz resume to continue)
      feuz history [--json]                    list every timer started, newest first
      feuz move <bar> <top|bottom|up|down|N>   reorder a bar
      feuz position [<where>]                  show or set where bars appear:
                                               \(Anchor.allCases.map(\.rawValue).joined(separator: ", "))
      feuz colors                              list colors
      feuz sounds                              list alert sounds
      feuz skill install [--dir <dir>]         install the agent skill (default: ~/.claude/skills)
      feuz skill show                          print the agent skill
      feuz quit                                quit the overlay and menu bar app (bars are kept)

    DURATIONS
      90s  5m  1h30m  1.5h  "2 min"  25 (a bare number means minutes)
      4:30 (m:ss)  1:00:00 (h:mm:ss)  @14:30  @3pm  @9:15am (until a time of day)

    BARS
      Refer to a bar by name (case-insensitive; a unique prefix works) or by position (1 = top).
      Starting a bar with an existing name restarts it in place.
    """
}

private struct ListItem: Encodable {
    let position: Int
    let id: String
    let name: String
    let color: String
    let durationSeconds: Double
    let remainingSeconds: Double
    let endsAt: Date
    let done: Bool
    let paused: Bool
    let sound: String?

    init(position: Int, bar: Bar, now: Date) {
        self.position = position
        id = bar.id
        name = bar.name
        color = bar.color
        durationSeconds = bar.duration
        remainingSeconds = (bar.remaining(at: now) * 10).rounded() / 10
        // A paused bar's end keeps moving, so report when it would end if resumed now.
        endsAt = now.addingTimeInterval(bar.remaining(at: now))
        done = bar.isDone(at: now)
        paused = bar.isPaused
        sound = bar.sound
    }
}

// Args is a small option parser. It supports `--name value`, `--name=value`, single-letter aliases
// from `short`, boolean flags, and `--` to end options. Options can appear anywhere among the
// positional words, and anything unknown is an error.
struct Args {
    var positional: [String] = []
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(_ argv: [String], values valued: Set<String> = [], flags known: Set<String> = [], short: [Character: String] = [:]) throws {
        var i = 0
        var literal = false
        while i < argv.count {
            let arg = argv[i]
            i += 1
            if literal || arg == "-" || !arg.hasPrefix("-") {
                positional.append(arg)
                continue
            }
            if arg == "--" {
                literal = true
                continue
            }
            var name: String
            var inline: String?
            if arg.hasPrefix("--") {
                let body = arg.dropFirst(2)
                if let eq = body.firstIndex(of: "=") {
                    name = String(body[..<eq])
                    inline = String(body[body.index(after: eq)...])
                } else {
                    name = String(body)
                }
            } else {
                guard arg.count == 2, let letter = arg.last, let long = short[letter] else {
                    throw FeuzError("unknown option \(arg)")
                }
                name = long
            }
            if valued.contains(name) {
                if let inline {
                    values[name] = inline
                } else {
                    guard i < argv.count else { throw FeuzError("--\(name) needs a value") }
                    values[name] = argv[i]
                    i += 1
                }
            } else if known.contains(name), inline == nil {
                flags.insert(name)
            } else {
                throw FeuzError("unknown option \(arg)")
            }
        }
    }
}

enum Term {
    static let colored = isatty(STDOUT_FILENO) != 0 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil

    static func paint(_ text: String, color: String) -> String {
        guard colored else { return text }
        let (r, g, b) = Palette.rgb(color)
        return "\u{1B}[38;2;\(Int(r * 255));\(Int(g * 255));\(Int(b * 255))m\(text)\u{1B}[0m"
    }

    static func dim(_ text: String) -> String {
        colored ? "\u{1B}[2m\(text)\u{1B}[0m" : text
    }

    static func meter(_ fraction: Double, color: String, width: Int = 20) -> String {
        let filled = Int((fraction * Double(width)).rounded())
        return paint(String(repeating: "█", count: filled), color: color) + dim(String(repeating: "░", count: width - filled))
    }
}

private extension String {
    func leftPad(_ width: Int) -> String {
        count >= width ? self : String(repeating: " ", count: width - count) + self
    }
}
