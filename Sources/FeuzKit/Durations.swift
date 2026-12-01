import Foundation

private let unitPattern = try! NSRegularExpression(
    pattern: #"(\d+(?:\.\d+)?)\s*(hours|hour|hrs|hr|h|minutes|minute|mins|min|m|seconds|second|secs|sec|s)"#
)

// parseDuration turns user input into seconds, or nil if it isn't a duration. It accepts:
// - "@<time>": until the next occurrence of a time of day, see parseClockTime
// - a bare number: minutes
// - "m:ss" or "h:mm:ss"
// - number-unit pairs like "1h30m", "1.5h", or "2 min"
func parseDuration(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> TimeInterval? {
    let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
    guard !s.isEmpty else { return nil }
    if s.hasPrefix("@") {
        guard let target = parseClockTime(String(s.dropFirst()), now: now, calendar: calendar) else { return nil }
        return target.timeIntervalSince(now)
    }
    // Check the characters first; Double() alone would also accept "inf", "nan", and hex.
    if s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) {
        guard let minutes = Double(s), minutes.isFinite, minutes > 0 else { return nil }
        return minutes * 60
    }
    if s.contains(":") {
        return parseColon(s)
    }
    return parseUnits(s)
}

// parseClockTime returns the next occurrence of a time of day: "14:30", "3pm", "9:15am", or "9:15a".
// Without am/pm it's a 24-hour time. A time that has already passed today means tomorrow.
func parseClockTime(_ raw: String, now: Date, calendar: Calendar = .current) -> Date? {
    var s = raw.replacingOccurrences(of: " ", with: "").lowercased()
    var pm: Bool?
    if s.hasSuffix("am") || s.hasSuffix("pm") {
        pm = s.hasSuffix("pm")
        s.removeLast(2)
    } else if s.hasSuffix("a") || s.hasSuffix("p") {
        pm = s.hasSuffix("p")
        s.removeLast()
    }
    let parts = s.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 1 || parts.count == 2,
          (1...2).contains(parts[0].count), parts[0].allSatisfy(\.isASCII),
          let hour = Int(parts[0])
    else { return nil }

    var minute = 0
    if parts.count == 2 {
        guard parts[1].count == 2, parts[1].allSatisfy(\.isASCII), let m = Int(parts[1]), (0..<60).contains(m) else { return nil }
        minute = m
    }

    var hour24 = hour
    if let pm {
        guard (1...12).contains(hour) else { return nil }
        hour24 = hour % 12 + (pm ? 12 : 0)
    } else {
        guard (0...23).contains(hour) else { return nil }
    }

    var components = calendar.dateComponents([.year, .month, .day], from: now)
    components.hour = hour24
    components.minute = minute
    components.second = 0
    guard var date = calendar.date(from: components) else { return nil }
    if date <= now {
        date = calendar.date(byAdding: .day, value: 1, to: date) ?? date
    }
    return date
}

private func parseColon(_ s: String) -> TimeInterval? {
    let parts = s.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3,
          parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
    else { return nil }
    let numbers = parts.compactMap { Int($0) }
    guard numbers.count == parts.count, numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
    let total = numbers.reduce(0) { $0 * 60 + $1 }
    return total > 0 ? TimeInterval(total) : nil
}

// parseUnits sums number-unit pairs. Only whitespace may sit between pairs, so trailing junk like the
// "s" in "5ms" or a unitless "30" in "1h30" rejects the whole input.
private func parseUnits(_ s: String) -> TimeInterval? {
    let ns = s as NSString
    var cursor = 0
    var total = 0.0
    var matched = false
    for match in unitPattern.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        let gap = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
        guard gap.allSatisfy(\.isWhitespace), let value = Double(ns.substring(with: match.range(at: 1))) else { return nil }
        let unit = ns.substring(with: match.range(at: 2))
        total += value * (unit.hasPrefix("h") ? 3600 : unit.hasPrefix("m") ? 60 : 1)
        cursor = match.range.location + match.range.length
        matched = true
    }
    guard matched, ns.substring(from: cursor).allSatisfy(\.isWhitespace), total.isFinite, total > 0 else { return nil }
    return total
}

// formatClock renders a countdown as "m:ss" or "h:mm:ss".
// Seconds round up so a fresh 5m bar reads 5:00 and 0:00 only shows once it's actually done.
func formatClock(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded(.up)))
    let h = total / 3600, m = total / 60 % 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

func formatSpan(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded()))
    let h = total / 3600, m = total / 60 % 60, s = total % 60
    var parts: [String] = []
    if h > 0 { parts.append("\(h)h") }
    if m > 0 { parts.append("\(m)m") }
    if s > 0 || parts.isEmpty { parts.append("\(s)s") }
    return parts.joined(separator: " ")
}

func formatEnd(_ end: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
    if calendar.isDate(end, inSameDayAs: now) {
        return end.formatted(date: .omitted, time: .shortened)
    }
    return end.formatted(date: .abbreviated, time: .shortened)
}
