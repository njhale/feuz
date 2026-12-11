import AppKit
import SwiftUI

// Snapshot renders feuz's visuals to a PNG for checking the design without opening any windows.
// It backs the hidden `feuz _render <path> [bars|icon|panel|history|burn|demo]` command used by
// `make preview` and `make demo`:
// - bars: every bar state on a dark and a light background (animations can't be captured; these are
//   stills)
// - icon: the app icon and the menu bar icon in light and dark menu bars
// - panel: each step of the New Timer wizard over light and dark backdrops
// - history: the history panel with a few days of sample timers
// - burn: every palette color through its burn-down stages, to check each one visibly shifts
// - demo: the README's animated demo, as numbered PNG frames in the folder at path (see Demo)
@MainActor
enum Snapshot {
    static func render(to path: String, what: String) throws {
        if what == "demo" { return try Demo.render(to: path) }
        let image: NSBitmapImageRep?
        switch what {
        case "bars": image = renderSwiftUI(states())
        case "icon": image = renderSwiftUI(icons())
        case "panel": image = renderPanel()
        case "history": image = renderHistory()
        case "burn": image = renderSwiftUI(burnGrid())
        default: throw FeuzError("unknown snapshot \"\(what)\" (bars, icon, panel, history, or burn)")
        }
        guard let png = image?.representation(using: .png, properties: [:]) else { throw FeuzError("render failed") }
        try png.write(to: URL(fileURLWithPath: path))
        print(path)
    }

    private static func renderSwiftUI(_ view: some View) -> NSBitmapImageRep? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage.map { NSBitmapImageRep(cgImage: $0) }
    }

    // renderPanel draws each step of the New Timer wizard over a light and a dark backdrop, through
    // AppKit, since ImageRenderer can't draw text fields.
    private static func renderPanel() -> NSBitmapImageRep? {
        let steps: [(NewTimerForm.Step, String, String, Double)] = [
            (.name, "", "", 0.62),
            (.name, "Deep wo", "", 0.62),
            (.duration, "Deep work", "", 0.62),
            (.duration, "Deep work", "25m", 0.62),
            (.color, "Deep work", "25m", 0.15),
        ]
        let rows = [Color(white: 0.93), Color(white: 0.14)].map { backdrop in
            let row = NSStackView(views: steps.map { step, name, duration, hue in
                let form = NewTimerForm()
                form.step = step
                form.name = name
                form.duration = duration
                form.hue = hue
                let host = NSHostingView(rootView: NewTimerView(form: form).background(backdrop))
                host.frame.size = host.fittingSize
                return host
            })
            row.orientation = .vertical
            row.spacing = 0
            return row
        }
        let panels = NSStackView(views: rows)
        panels.orientation = .horizontal
        panels.spacing = 0
        panels.frame.size = panels.fittingSize
        let window = NSWindow(contentRect: panels.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = NSColor(white: 0.5, alpha: 1)
        window.contentView = panels
        panels.layoutSubtreeIfNeeded()
        guard let rep = panels.bitmapImageRepForCachingDisplay(in: panels.bounds) else { return nil }
        panels.cacheDisplay(in: panels.bounds, to: rep)
        return rep
    }

    private static func renderHistory() -> NSBitmapImageRep? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func entry(_ name: String, _ color: String, day: Int, hour: Double, minutes: Double) -> HistoryEntry {
            let start = calendar.date(byAdding: .day, value: -day, to: today)!.addingTimeInterval(hour * 3600)
            return HistoryEntry(Bar(id: "\(name)\(day)\(hour)", name: name, color: color, start: start, duration: minutes * 60, sound: nil))
        }
        let days = History.days([
            entry("Deep work", "#6f8cf0", day: 0, hour: 9, minutes: 50),
            entry("Tea", "green", day: 0, hour: 9.5, minutes: 4),
            entry("Standup", "orange", day: 0, hour: 10.25, minutes: 15),
            entry("Deep work", "#6f8cf0", day: 0, hour: 11, minutes: 50),
            entry("Provisioning emails", "pink", day: 1, hour: 8.5, minutes: 30),
            entry("Laundry", "purple", day: 1, hour: 13, minutes: 45),
            entry("Build", "cyan", day: 1, hour: 13.2, minutes: 12),
            entry("Pomodoro", "red", day: 3, hour: 15, minutes: 25),
        ])
        let now = Date()
        let overlay = VStack(spacing: Metrics.historyGap) {
            VStack(spacing: Metrics.spacing) {
                BarView(bar: bar("Deep work", "#6f8cf0", elapsed: 600, of: 3000, now: now), now: now, restingOpacity: 0.5, still: true)
                BarView(bar: bar("Tea", "green", elapsed: 100, of: 240, now: now), now: now, hovered: true, still: true)
            }
            HistoryPanel(days: days, height: 460, solidBackground: true)
        }
        .padding(Metrics.pad)
        let panels = NSHostingView(rootView: overlay.background(LinearGradient(
            colors: [Color(red: 0.35, green: 0.45, blue: 0.6), Color(red: 0.75, green: 0.7, blue: 0.65)],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )))
        panels.frame.size = panels.fittingSize
        let window = NSWindow(contentRect: panels.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = panels
        panels.layoutSubtreeIfNeeded()
        guard let rep = panels.bitmapImageRepForCachingDisplay(in: panels.bounds) else { return nil }
        panels.cacheDisplay(in: panels.bounds, to: rep)
        return rep
    }

    private static func bar(_ name: String, _ color: String, elapsed: Double, of duration: Double, now: Date) -> Bar {
        Bar(id: name, name: name, color: color, start: now.addingTimeInterval(-elapsed), duration: duration, sound: nil)
    }

    private static func states() -> some View {
        let now = Date()
        var paused = bar("Deploy check", "yellow", elapsed: 30, of: 600, now: now)
        paused.pausedAt = now.addingTimeInterval(-20)
        var silenced = bar("Oven", "red", elapsed: 640, of: 600, now: now)
        silenced.silenced = true
        // The same blue timer through its burn-down stages, then other states.
        let rows: [(Bar, Bool)] = [
            (bar("Deep work", "blue", elapsed: 150, of: 1500, now: now), false),
            (bar("Deep work", "blue", elapsed: 450, of: 1500, now: now), false),
            (bar("Deep work", "blue", elapsed: 900, of: 1500, now: now), false),
            (bar("Deep work", "blue", elapsed: 1300, of: 1500, now: now), false),
            (bar("Tea", "green", elapsed: 150, of: 240, now: now), true),
            (paused, false),
            (bar("Laundry", "purple", elapsed: 1803, of: 1800, now: now), false),
            (bar("Build", "green", elapsed: 1204, of: 1200, now: now), true),
            (silenced, false),
        ]
        let stack = VStack(spacing: Metrics.spacing) {
            ForEach(rows.indices, id: \.self) { i in
                BarView(bar: rows[i].0, now: now, hovered: rows[i].1, restingOpacity: Settings.defaultOpacity, still: true)
            }
            BarView(
                bar: bar("Bigger", "mint", elapsed: 200, of: 600, now: now), now: now,
                restingOpacity: Settings.defaultOpacity, scale: 1.3, still: true
            )
        }
        .padding(40)
        return HStack(spacing: 0) {
            stack.background(LinearGradient(
                colors: [Color(red: 0.10, green: 0.12, blue: 0.20), Color(red: 0.28, green: 0.17, blue: 0.33)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            stack.background(LinearGradient(
                colors: [Color(red: 0.95, green: 0.95, blue: 0.97), Color(red: 0.78, green: 0.85, blue: 0.95)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
        }
    }

    // burnGrid shows each palette color as a column, at rest in each quarter and then finished.
    private static func burnGrid() -> some View {
        let now = Date()
        let elapsed: [Double] = [0.1, 0.4, 0.65, 0.9, 1.2]
        return HStack(alignment: .top, spacing: 24) {
            ForEach(Palette.colors, id: \.name) { color in
                VStack(spacing: Metrics.spacing) {
                    ForEach(elapsed, id: \.self) { e in
                        let b = bar(color.name, color.name, elapsed: e * 600, of: 600, now: now)
                        BarView(bar: b, now: now, still: true)
                    }
                }
            }
        }
        .padding(40)
        .background(Color(red: 0.10, green: 0.12, blue: 0.20))
    }

    private static func icons() -> some View {
        HStack(spacing: 32) {
            AppIconView().frame(width: 256, height: 256)
            VStack(alignment: .leading, spacing: 16) {
                menuBarSample(ink: .black, background: Color(white: 0.92))
                menuBarSample(ink: .white, background: Color(white: 0.16))
                HStack(spacing: 16) {
                    AppIconView().frame(width: 64, height: 64)
                    AppIconView().frame(width: 32, height: 32)
                    AppIconView().frame(width: 16, height: 16)
                }
            }
        }
        .padding(32)
        .background(Color(white: 0.6))
    }

    private static func menuBarSample(ink: Color, background: Color) -> some View {
        HStack(spacing: 4) {
            DynamiteMark(style: .template(ink)).frame(width: 18, height: 18)
            Text("12:34").font(.system(size: 13)).monospacedDigit().foregroundStyle(ink)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(background)
    }
}
