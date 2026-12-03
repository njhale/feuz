import AppKit
import SwiftUI

// HistoryPanel is the history as it opens inside the overlay, next to the bars: every timer started,
// grouped by day, newest first, each day with a timeline of when its timers ran.
// The panel's buttons are only drawn here; OverlayController handles their clicks through HitTargets.
struct HistoryPanel: View {
    let days: [HistoryDay]
    let height: CGFloat
    // Solid background for snapshots, which can't capture the blur.
    var solidBackground = false
    // Matches the bars, which the user can resize.
    var width = Metrics.barWidth

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                DynamiteMark(style: .template(.white)).frame(width: 15, height: 15)
                Text("History").font(.system(size: 13, weight: .semibold, design: .rounded))
                Spacer()
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .hitTarget("close:history")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            if days.isEmpty {
                Text("No timers yet")
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(days) { day in
                            DaySection(day: day)
                        }
                    }
                    .padding(12)
                }
                .hitTarget("history-rows")
            }
        }
        .foregroundStyle(Color.white)
        .frame(width: width, height: height)
        .background {
            if solidBackground {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(white: 0.13))
            } else {
                VisualEffectBackground(cornerRadius: 16)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .environment(\.colorScheme, .dark)
        .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
    }
}

// DaySection is one day: a title, a timeline of when its timers ran, and a row per timer.
struct DaySection: View {
    let day: HistoryDay

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(History.dayTitle(day.day)).font(.system(size: 13, weight: .semibold, design: .rounded))
                Spacer()
                Text(summary).font(.system(size: 11)).foregroundStyle(Color.secondary)
            }
            DayTimeline(entries: day.entries)
            VStack(spacing: 0) {
                ForEach(day.entries) { entry in
                    HistoryRow(entry: entry)
                }
            }
        }
    }

    private var summary: String {
        let count = day.entries.count
        let total = day.entries.reduce(0) { $0 + $1.duration }
        return "\(count) timer\(count == 1 ? "" : "s") · \(formatSpan(total))"
    }
}

// DayTimeline draws a day's timers on a time axis, each a colored block from when it started to when
// it was due to end. Timers that overlap stack into lanes. The axis spans whole hours around them,
// at least two.
struct DayTimeline: View {
    let entries: [HistoryEntry]

    private static let laneHeight: CGFloat = 8
    private static let laneGap: CGFloat = 3
    private static let labelHeight: CGFloat = 13

    var body: some View {
        let lanes = Self.lanes(entries)
        let (from, to) = Self.span(entries)
        let lanesHeight = CGFloat(lanes.count) * (Self.laneHeight + Self.laneGap) - Self.laneGap
        GeometryReader { geo in
            let scale = geo.size.width / to.timeIntervalSince(from)
            let hours = Self.hours(from: from, to: to)
            // Label every hour, or every few when they'd crowd each other.
            let every = max(1, Int((40 / (3600 * scale)).rounded(.up)))
            ZStack(alignment: .topLeading) {
                ForEach(Array(hours.enumerated()), id: \.offset) { i, hour in
                    let x = hour.timeIntervalSince(from) * scale
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(width: 1, height: lanesHeight + 4)
                        .offset(x: x)
                    if i % every == 0, x < geo.size.width - 26 {
                        Text(hour.formatted(.dateTime.hour()))
                            .font(.system(size: 9))
                            .foregroundStyle(Color.secondary)
                            .fixedSize()
                            .offset(x: x + 3, y: lanesHeight + 4)
                    }
                }
                ForEach(Array(lanes.enumerated()), id: \.offset) { lane, entries in
                    ForEach(entries) { entry in
                        let look = BarLook(entry.color)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(LinearGradient(colors: [look.bright, look.tint], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, entry.duration * scale), height: Self.laneHeight)
                            .offset(x: entry.startedAt.timeIntervalSince(from) * scale, y: CGFloat(lane) * (Self.laneHeight + Self.laneGap))
                    }
                }
            }
        }
        .frame(height: lanesHeight + 4 + Self.labelHeight)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
    }

    // lanes packs entries into as few rows as possible without overlaps, placing each in the first
    // lane that's free by the time it starts.
    static func lanes(_ entries: [HistoryEntry]) -> [[HistoryEntry]] {
        var lanes: [[HistoryEntry]] = []
        var ends: [Date] = []
        for entry in entries.sorted(by: { $0.startedAt < $1.startedAt }) {
            if let i = ends.firstIndex(where: { $0 <= entry.startedAt }) {
                lanes[i].append(entry)
                ends[i] = entry.end
            } else {
                lanes.append([entry])
                ends.append(entry.end)
            }
        }
        return lanes
    }

    static func span(_ entries: [HistoryEntry], calendar: Calendar = .current) -> (Date, Date) {
        let first = entries.map(\.startedAt).min() ?? Date()
        let last = entries.map(\.end).max() ?? first
        let from = calendar.dateInterval(of: .hour, for: first)?.start ?? first
        var to = calendar.dateInterval(of: .hour, for: last)?.end ?? last
        if to.timeIntervalSince(from) < 2 * 3600 {
            to = from.addingTimeInterval(2 * 3600)
        }
        return (from, to)
    }

    private static func hours(from: Date, to: Date) -> [Date] {
        stride(from: 0, through: to.timeIntervalSince(from), by: 3600).map { from.addingTimeInterval($0) }
    }
}

// HistoryRow is one past timer, with a button to start it again.
struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        let look = BarLook(entry.color)
        HStack(spacing: 8) {
            Capsule()
                .fill(LinearGradient(colors: [look.bright, look.tint], startPoint: .leading, endPoint: .trailing))
                .frame(width: 16, height: 8)
            Text(entry.name).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 6)
            Text(formatSpan(entry.duration))
                .foregroundStyle(Color.secondary)
                .monospacedDigit()
            Text(entry.startedAt.formatted(date: .omitted, time: .shortened))
                .foregroundStyle(Color.secondary)
                .monospacedDigit()
                .frame(width: 58, alignment: .trailing)
            Image(systemName: "play.fill")
                .font(.system(size: 8, weight: .heavy))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.white.opacity(0.14)))
                .hitTarget("again:\(entry.id)")
        }
        .font(.system(size: 12))
        .frame(height: 26)
    }
}

// VisualEffectBackground is the translucent, blurred background used by system HUDs.
struct VisualEffectBackground: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        // maskImage (rather than a layer corner radius) is what rounds a visual effect view's blur.
        view.maskImage = NSImage(size: NSSize(width: cornerRadius * 2 + 1, height: cornerRadius * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        view.maskImage?.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        view.maskImage?.resizingMode = .stretch
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
