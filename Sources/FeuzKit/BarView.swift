import AppKit
import SwiftUI

// OverlayRoot stacks the bars at the pinned edge of the overlay panel.
// Bar visuals are a pure function of the time, so a timeline drives them at the rate the controller
// picks, pausing when nothing is changing. Adding, removing, and reordering are animated by the spring
// in OverlayController.reload.
struct OverlayRoot: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let interval = model.frameInterval
        TimelineView(.animation(minimumInterval: interval ?? 1, paused: interval == nil)) { context in
            VStack(spacing: Metrics.spacing) {
                ForEach(model.bars) { bar in
                    BarView(bar: bar, now: context.date, finishedAt: model.finishedAt[bar.id])
                        .transition(transition)
                }
            }
            .padding(Metrics.pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.top ? .top : .bottom)
        }
    }

    private var transition: AnyTransition {
        .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.96))
                .combined(with: .offset(y: model.top ? -8 : 8)),
            removal: .opacity.combined(with: .scale(scale: 0.96))
        )
    }
}

// BarView renders one bar at a moment in time.
// The finish effect is deliberately quiet: the track takes on the bar's color, a soft glow swells and
// settles, the bar gives a small bounce, and a checkmark fades in. Nothing flashes or repeats.
struct BarView: View {
    let bar: Bar
    let now: Date
    let finishedAt: Date?

    var body: some View {
        let look = BarLook(bar.color)
        let phase = BarPhase(bar: bar, now: now, finishedAt: finishedAt)
        BarBody(bar: bar, look: look, phase: phase)
            .shadow(color: look.tint.opacity(0.55 * phase.bloom + 0.2 * phase.settle), radius: 6 + 8 * phase.bloom)
            .shadow(color: Color.black.opacity(0.28), radius: 4, y: 2)
            .scaleEffect(phase.pop)
    }
}

// BarLook derives the shades of a bar's color.
struct BarLook {
    let tint: Color
    let bright: Color
    let soft: Color

    init(_ color: String) {
        let (r, g, b) = Palette.rgb(color)
        let base = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        tint = Color(nsColor: base)
        bright = Color(nsColor: base.blended(withFraction: 0.15, of: .white) ?? base)
        soft = Color(nsColor: base.blended(withFraction: 0.45, of: .white) ?? base)
    }
}

// BarPhase computes every time-dependent value a bar needs to draw at `now`.
struct BarPhase {
    let fraction: Double
    let remaining: TimeInterval
    let done: Bool
    // Eases from 0 to 1 over the first 0.8s after finishing, then holds at 1.
    let settle: Double
    // Rises and falls once over the first 1.2s after finishing.
    let bloom: Double
    let pop: CGFloat

    init(bar: Bar, now: Date, finishedAt: Date?) {
        fraction = bar.fraction(at: now)
        remaining = bar.remaining(at: now)
        done = bar.isDone(at: now)
        let since = done ? max(0, now.timeIntervalSince(finishedAt ?? bar.end)) : 0

        settle = done ? 1 - pow(1 - min(1, since / 0.8), 3) : 0
        bloom = done && since < 1.2 ? sin(since / 1.2 * .pi) : 0
        pop = done && since < 0.6 ? CGFloat(1 + 0.03 * sin(since / 0.6 * .pi)) : 1
    }
}

struct BarBody: View {
    let bar: Bar
    let look: BarLook
    let phase: BarPhase

    private let size = CGSize(width: Metrics.barWidth, height: Metrics.barHeight)

    var body: some View {
        ZStack(alignment: .leading) {
            // Dark track so bars read on any wallpaper, faintly tinted, and filled in with color once done.
            Capsule().fill(Color.black.opacity(0.5))
            Capsule().fill(look.tint.opacity(0.1 + 0.28 * phase.settle))
            fill
            labels
        }
        .frame(width: size.width, height: size.height)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12 * (1 - phase.settle)), lineWidth: 1))
        .overlay(Capsule().strokeBorder(look.soft.opacity(0.55 * phase.settle), lineWidth: 1))
    }

    // fill is the colored portion that empties from the right.
    // The gradient spans the full bar and is masked down to the remaining width, so the colors stay
    // put rather than squeezing as the bar shrinks.
    private var fill: some View {
        ZStack {
            LinearGradient(colors: [look.bright, look.tint], startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0)], startPoint: .top, endPoint: .center)
        }
        .frame(width: size.width, height: size.height)
        .mask(alignment: .leading) { Rectangle().frame(width: size.width * phase.fraction) }
        .clipShape(Capsule())
    }

    private var labels: some View {
        HStack(spacing: 6) {
            if phase.done {
                Image(systemName: "checkmark.circle.fill")
                    .opacity(phase.settle)
            }
            Text(bar.name)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(phase.done ? "done" : formatClock(phase.remaining))
                .monospacedDigit()
        }
        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
        .foregroundStyle(Color.white)
        .shadow(color: Color.black.opacity(0.5), radius: 1, x: 0, y: 0.5)
        .padding(.horizontal, 12)
        .frame(width: size.width, height: size.height)
    }
}
