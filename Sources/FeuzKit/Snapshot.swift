import AppKit
import SwiftUI

// Snapshot renders sample bars to a PNG for checking the design without opening the overlay.
// It backs the hidden `feuz _render <path> [finish]` command used by `make preview`; "finish" renders
// the finish effect frame by frame instead.
@MainActor
enum Snapshot {
    static func render(to path: String, finish: Bool) throws {
        let view = finish ? AnyView(finishSequence()) : AnyView(states())
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw FeuzError("render failed") }
        try png.write(to: URL(fileURLWithPath: path))
        print(path)
    }

    private static func bar(_ name: String, _ color: String, elapsed: Double, of duration: Double, now: Date) -> Bar {
        Bar(id: name, name: name, color: color, start: now.addingTimeInterval(-elapsed), duration: duration, sound: nil)
    }

    private static func states() -> some View {
        let now = Date()
        let rows: [(Bar, Date?)] = [
            (bar("Deep work", "blue", elapsed: 540, of: 1500, now: now), nil),
            (bar("Tea", "green", elapsed: 150, of: 240, now: now), nil),
            (bar("Standup", "orange", elapsed: 295.2, of: 300, now: now), nil),
            (bar("Deploy check", "yellow", elapsed: 30, of: 600, now: now), nil),
            (bar("Build", "pink", elapsed: 120.3, of: 120, now: now), now.addingTimeInterval(-0.3)),
            (bar("Laundry", "purple", elapsed: 1805, of: 1800, now: now), now.addingTimeInterval(-5)),
        ]
        let stack = VStack(spacing: Metrics.spacing) {
            ForEach(rows.indices, id: \.self) { i in
                BarView(bar: rows[i].0, now: now, finishedAt: rows[i].1)
            }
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

    private static func finishSequence() -> some View {
        let now = Date()
        let finished = bar("Pomodoro", "pink", elapsed: 1500, of: 1500, now: now)
        let moments: [Double] = [0, 0.15, 0.3, 0.6, 0.9, 1.5]
        return VStack(spacing: 16) {
            ForEach(moments, id: \.self) { since in
                BarView(bar: finished, now: now.addingTimeInterval(since), finishedAt: now)
            }
        }
        .padding(40)
        .background(Color(red: 0.10, green: 0.12, blue: 0.20))
    }
}
