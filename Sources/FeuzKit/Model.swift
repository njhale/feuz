import Foundation

struct FeuzError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// Bar is one named countdown. Its progress is derived from start and duration, so nothing needs to
// tick it forward. Restarting a bar gives it a new id, which resets the overlay's finish state.
// A paused bar is frozen at pausedAt; resuming pushes start forward by the time spent paused.
// A finished bar rings until it's silenced, and stays until it's removed.
struct Bar: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var color: String
    var start: Date
    var duration: TimeInterval
    var sound: String?
    var pausedAt: Date?
    var silenced = false

    init(id: String, name: String, color: String, start: Date, duration: TimeInterval, sound: String?) {
        self.id = id
        self.name = name
        self.color = color
        self.start = start
        self.duration = duration
        self.sound = sound
    }

    // Optional fields fall back to defaults so a hand-edited or older board still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? Palette.colors[0].name
        start = try c.decode(Date.self, forKey: .start)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        sound = try c.decodeIfPresent(String.self, forKey: .sound)
        pausedAt = try c.decodeIfPresent(Date.self, forKey: .pausedAt)
        silenced = try c.decodeIfPresent(Bool.self, forKey: .silenced) ?? false
    }

    var end: Date { start.addingTimeInterval(duration) }
    var isPaused: Bool { pausedAt != nil }

    // clock is the bar's own time: now, or the moment it was paused.
    private func clock(_ now: Date) -> Date { pausedAt.map { min($0, now) } ?? now }

    func remaining(at now: Date) -> TimeInterval { max(0, end.timeIntervalSince(clock(now))) }

    func elapsed(at now: Date) -> TimeInterval { duration - remaining(at: now) }

    func fraction(at now: Date) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, remaining(at: now) / duration))
    }

    func isDone(at now: Date) -> Bool { clock(now) >= end }
}

enum Anchor: String, Codable, CaseIterable {
    case topLeft = "top-left"
    case top
    case topRight = "top-right"
    case bottomLeft = "bottom-left"
    case bottom
    case bottomRight = "bottom-right"

    enum Column { case leading, center, trailing }

    var isTop: Bool { self == .topLeft || self == .top || self == .topRight }

    var column: Column {
        switch self {
        case .topLeft, .bottomLeft: .leading
        case .top, .bottom: .center
        case .topRight, .bottomRight: .trailing
        }
    }

    // init(loose:) accepts the canonical names plus short forms like "br" and spellings like "top center".
    init?(loose: String) {
        let key = loose.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
        let aliases: [String: Anchor] = [
            "tl": .topLeft, "t": .top, "tr": .topRight, "bl": .bottomLeft, "b": .bottom, "br": .bottomRight,
            "top-center": .top, "bottom-center": .bottom,
        ]
        guard let anchor = Anchor(rawValue: key) ?? aliases[key] else { return nil }
        self = anchor
    }
}

enum Destination: Equatable {
    case top, bottom, up, down
    case position(Int)

    init?(_ word: String) {
        switch word.lowercased() {
        case "top", "first": self = .top
        case "bottom", "last": self = .bottom
        case "up": self = .up
        case "down": self = .down
        default:
            guard let n = Int(word), n >= 1 else { return nil }
            self = .position(n)
        }
    }
}

// Placement is where the user dragged the stack, in global screen coordinates.
// (x, y) is the stack's top-left corner when it grows down, or its bottom-left when it grows up.
struct Placement: Codable, Equatable {
    var x: Double
    var y: Double
    var growsDown: Bool
}

// Settings are the preferences chosen from the menu bar.
struct Settings: Codable, Equatable {
    // Alert sound for bars started without an explicit --sound: a name, a file path, or "none".
    var sound = Sounds.defaultName
    // Show the time left on the next bar to finish beside the menu bar icon.
    var menuBarTime = true
    // How opaque bars are while the mouse isn't over them.
    var opacity = Settings.defaultOpacity
    // How big bars are, relative to their normal size. Hovering a bar and pressing + or - changes it.
    var scale = 1.0

    static let defaultOpacity = 0.5
    static let opacityRange = 0.2...1.0
    static let scaleRange = 0.8...1.6
    static let scaleStep = 0.1

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sound = try c.decodeIfPresent(String.self, forKey: .sound) ?? Sounds.defaultName
        menuBarTime = try c.decodeIfPresent(Bool.self, forKey: .menuBarTime) ?? true
        let opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? Settings.defaultOpacity
        self.opacity = min(Settings.opacityRange.upperBound, max(Settings.opacityRange.lowerBound, opacity))
        let scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        self.scale = min(Settings.scaleRange.upperBound, max(Settings.scaleRange.lowerBound, scale))
    }
}

struct Board: Codable, Equatable {
    var bars: [Bar] = []
    var anchor: Anchor = .topRight
    // Set when the user drags the stack; overrides anchor until a corner is chosen again.
    var placement: Placement?
    var settings = Settings()
    var colorCursor = 0

    init() {}

    // Unknown or missing fields fall back to defaults rather than losing the bars.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bars = try c.decodeIfPresent([Bar].self, forKey: .bars) ?? []
        anchor = (try? c.decode(Anchor.self, forKey: .anchor)) ?? .topRight
        placement = (try? c.decodeIfPresent(Placement.self, forKey: .placement)) ?? nil
        settings = (try? c.decodeIfPresent(Settings.self, forKey: .settings)) ?? Settings()
        colorCursor = try c.decodeIfPresent(Int.self, forKey: .colorCursor) ?? 0
    }

    // index resolves a user's reference to a bar. In order, it tries:
    // 1. An exact name, ignoring case (so a bar named "2" still wins over position 2)
    // 2. A position, 1 being the top
    // 3. A bar id, as printed by `list --json`
    // 4. A unique name prefix
    func index(of ref: String) throws -> Int {
        let key = ref.trimmingCharacters(in: .whitespaces)
        if let i = bars.firstIndex(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) {
            return i
        }
        if let n = Int(key) {
            guard n >= 1, n <= bars.count else {
                throw FeuzError("no bar at position \(n) (there \(bars.count == 1 ? "is" : "are") \(bars.count))")
            }
            return n - 1
        }
        if let i = bars.firstIndex(where: { $0.id == key }) {
            return i
        }
        let matches = bars.indices.filter { bars[$0].name.lowercased().hasPrefix(key.lowercased()) }
        if matches.count == 1 {
            return matches[0]
        }
        if matches.count > 1 {
            let names = matches.map { "\"\(bars[$0].name)\"" }.joined(separator: ", ")
            throw FeuzError("\"\(ref)\" matches several bars: \(names)")
        }
        throw FeuzError("no bar named \"\(ref)\"")
    }

    // move relocates the bar at index and returns where it landed. Out-of-range targets clamp to the ends.
    @discardableResult
    mutating func move(_ index: Int, to destination: Destination) -> Int {
        let last = bars.count - 1
        let target: Int
        switch destination {
        case .top: target = 0
        case .bottom: target = last
        case .up: target = max(0, index - 1)
        case .down: target = min(last, index + 1)
        case .position(let n): target = min(last, max(0, n - 1))
        }
        let bar = bars.remove(at: index)
        bars.insert(bar, at: target)
        return target
    }
}
