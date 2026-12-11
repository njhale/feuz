import AppKit
import QuartzCore
import SwiftUI

// OverlayRoot lays out the overlay panel: the stack of bars, plus the history on the side the stack
// grows toward when it's open.
// Each bar's motion runs in Core Animation (see TrackView), so SwiftUI only redraws the labels, once a
// second. The history sits outside that timeline. Adding, removing, and reordering bars are animated
// by the spring in OverlayController.reload.
// Where each bar, button, and the history land is reported up as HitTargets for click handling.
struct OverlayRoot: View {
    @ObservedObject var model: OverlayModel

    static let space = "overlay"

    var body: some View {
        VStack(spacing: Metrics.historyGap) {
            if model.historyOpen && !model.top {
                history
            }
            bars
            if model.historyOpen && model.top {
                history
            }
        }
        .padding(Metrics.pad)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.top ? .top : .bottom)
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(HitTargets.self) { targets in model.targets = targets }
    }

    private var bars: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            // The schedule's dates can trail a redraw from elsewhere (a bar finishing, say), so read
            // the clock directly.
            let now = Date()
            VStack(spacing: Metrics.spacing * model.scale) {
                ForEach(model.bars) { bar in
                    let hovered = model.hovered == bar.id
                    BarView(bar: bar, now: now, hovered: hovered, restingOpacity: model.opacity, scale: model.scale)
                        .animation(.easeOut(duration: 0.15), value: hovered)
                        .transition(transition)
                }
            }
        }
    }

    private var history: some View {
        HistoryPanel(days: model.history, height: model.historyHeight, width: Metrics.barWidth * model.scale)
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: model.top ? .top : .bottom)))
    }

    private var transition: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: model.top ? -8 : 8)),
            removal: .opacity
        )
    }
}

// BarView is one bar: a track that animates itself (see TrackView) under labels that SwiftUI updates.
// It's fully opaque while hovered or finished, and at the user's resting opacity otherwise. scale
// sizes everything relative to the normal bar. still draws a still of the track instead, for
// snapshots, since ImageRenderer can't draw AppKit views.
struct BarView: View {
    let bar: Bar
    let now: Date
    var hovered = false
    var restingOpacity = 1.0
    var scale: CGFloat = 1
    var still = false

    var body: some View {
        let phase = BarPhase(bar: bar, now: now)
        let track = TrackState(bar: bar, scale: scale)
        BarLabels(bar: bar, phase: phase, hovered: hovered, scale: scale)
            .background {
                // The track extends past the bar to leave room for its glow and rings.
                Group {
                    if still {
                        Image(decorative: TrackView.still(track, at: now), scale: 2)
                    } else {
                        BarTrack(state: track)
                    }
                }
                .padding(-TrackView.margin)
            }
            .hitTarget("bar:\(bar.id)")
            .opacity(hovered || phase.done ? 1 : restingOpacity)
    }
}

// HitTargets collects where each bar, its buttons, and the history are, in OverlayRoot's coordinate
// space. The overlay routes clicks itself (see OverlayHostingView), since any click that misses a
// button drags the whole stack.
struct HitTargets: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    // hitTarget reports this view's frame under key, such as "bar:<id>" or "pause:<id>".
    func hitTarget(_ key: String) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: HitTargets.self, value: [key: geo.frame(in: .named(OverlayRoot.space))])
        })
    }
}

// BarLook derives the shades of a bar's color, burned toward ember red by burn (0 is the bar's own
// color, 1 is fully burned). The NSColors feed Core Animation; the Colors, SwiftUI.
struct BarLook {
    let tintColor: NSColor
    let brightColor: NSColor
    let softColor: NSColor
    // A darker shade for text on white.
    let deepColor: NSColor
    // The part of the bar that has run out: the opposite hue, darkened so the remaining time stands out.
    let emptyColor: NSColor

    var tint: Color { Color(nsColor: tintColor) }
    var bright: Color { Color(nsColor: brightColor) }
    var deep: Color { Color(nsColor: deepColor) }

    init(_ color: String, burn: Double = 0) {
        let (r, g, b) = Palette.rgb(color)
        let base = Self.burned(NSColor(srgbRed: r, green: g, blue: b, alpha: 1), burn)
        tintColor = base
        brightColor = base.blended(withFraction: 0.15, of: .white) ?? base
        softColor = base.blended(withFraction: 0.45, of: .white) ?? base
        deepColor = base.blended(withFraction: 0.45, of: .black) ?? base
        let opposite = (base.hueComponent + 0.5).truncatingRemainder(dividingBy: 1)
        emptyColor = NSColor(
            hue: opposite, saturation: base.saturationComponent * 0.7, brightness: base.brightnessComponent * 0.42, alpha: 1
        )
    }

    // burned moves a color toward ember red: the hue turns the short way around the wheel, and it gets
    // more saturated and brighter. Blues pass through purple and magenta, greens through yellow and
    // orange. Colors that start near red still turn at least minTurn, carrying on past red, so every
    // stage visibly changes.
    static func burned(_ color: NSColor, _ burn: Double) -> NSColor {
        guard burn > 0 else { return color }
        let ember = (hue: 0.02, saturation: 0.86)
        let minTurn = 0.17
        let f = min(1, burn)
        var turn = ember.hue - color.hueComponent
        if turn > 0.5 {
            turn -= 1
        } else if turn < -0.5 {
            turn += 1
        }
        if abs(turn) < minTurn {
            turn = turn < 0 ? -minTurn : minTurn
        }
        let hue = (color.hueComponent + turn * f + 1).truncatingRemainder(dividingBy: 1)
        let saturation = color.saturationComponent + (ember.saturation - color.saturationComponent) * f
        let brightness = color.brightnessComponent + (1 - color.brightnessComponent) * f
        return NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
    }
}

// BarPhase is where a bar stands at a moment: what its labels show, and how far its color has burned.
struct BarPhase {
    // The time left, from 1 down to 0.
    var fraction = 1.0
    var remaining: TimeInterval = 0
    var done = false
    // How long past its end a finished bar has been ringing.
    var overtime: TimeInterval = 0
    // How many checkpoints the bar has passed.
    var passed = 0
    // How far the color has burned toward ember; see BarLook.
    var burn = 0.0

    // In the last quarter, stripes drift through the fill and the label counts down.
    var finalStretch: Bool { !done && passed == Self.marks.count }

    // Checkpoints, as fractions of the duration, and the burn reached at each. The burn before the
    // first is the bar's own color.
    static let marks = [0.25, 0.5, 0.75]
    static let burns = [0.0, 0.3, 0.55, 0.8]
    static let doneBurn = 0.92
    // How often a finished bar rings.
    static let ringPeriod: TimeInterval = 2.5
    // The chime for every checkpoint, played once at the first, twice at the second, and three times
    // at the third.
    static let checkpointSound = "Ping"

    // passed counts the checkpoints a running bar has reached.
    static func passed(_ bar: Bar, at now: Date) -> Int {
        let elapsed = bar.elapsed(at: now)
        return marks.filter { elapsed >= $0 * bar.duration }.count
    }

    init(bar: Bar, now: Date) {
        fraction = bar.fraction(at: now)
        remaining = bar.remaining(at: now)
        done = bar.isDone(at: now)
        overtime = max(0, now.timeIntervalSince(bar.end))
        passed = done ? Self.marks.count : Self.passed(bar, at: now)
        burn = done ? Self.doneBurn : Self.burns[passed]
    }
}

// BarLabels is the text and buttons over a bar: the name, the percentage of time used in the middle,
// and a time on the right (see time). Hovering adds the buttons. A finished bar shows how long it's
// been ringing and a Done button.
struct BarLabels: View {
    let bar: Bar
    let phase: BarPhase
    var hovered = false
    var scale: CGFloat = 1

    private var size: CGSize { Metrics.barSize(scale: scale) }

    var body: some View {
        HStack(spacing: 6 * scale) {
            if phase.done {
                Image(systemName: bar.silenced ? "bell.slash.fill" : "bell.fill")
            } else if bar.isPaused {
                Image(systemName: "pause.fill").font(.system(size: 9 * scale, weight: .bold))
            }
            Text(bar.name)
                .lineLimit(1)
                .truncationMode(.tail)
                // Stop short of the percentage.
                .frame(maxWidth: phase.done ? nil : size.width / 2 - (bar.isPaused ? 57 : 42) * scale, alignment: .leading)
            Spacer(minLength: 8 * scale)
            Text(Self.time(bar, phase, hovered: hovered))
                .monospacedDigit()
            if phase.done {
                if hovered {
                    control("arrow.clockwise", "restart")
                }
                Text("Done")
                    .font(.system(size: 11 * scale, weight: .bold, design: .rounded))
                    .foregroundStyle(BarLook(bar.color, burn: phase.burn).deep)
                    .padding(.horizontal, 9 * scale)
                    .frame(height: 20 * scale)
                    .background(Capsule().fill(Color.white))
                    .hitTarget("done:\(bar.id)")
            } else if hovered {
                HStack(spacing: 3 * scale) {
                    control("arrow.clockwise", "restart")
                    control(bar.isPaused ? "play.fill" : "pause.fill", "pause")
                    control("xmark", "remove")
                }
            }
        }
        .padding(.leading, 12 * scale)
        .padding(.trailing, (hovered || phase.done ? 5 : 12) * scale)
        .frame(width: size.width, height: size.height)
        .overlay {
            if !phase.done {
                Text(Self.percent(phase))
                    .font(.system(size: 11 * scale, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .opacity(0.85)
            }
        }
        .font(.system(size: 12.5 * scale, weight: .semibold, design: .rounded))
        .foregroundStyle(Color.white)
        .shadow(color: Color.black.opacity(0.5), radius: scale, x: 0, y: 0.5 * scale)
    }

    // time is the label on the right:
    // - when the bar will go off, until the last quarter
    // - the minutes and seconds left in the last quarter, while hovered, or while paused
    // - how long it's been ringing once it's finished
    static func time(_ bar: Bar, _ phase: BarPhase, hovered: Bool) -> String {
        if phase.done { return "+" + formatClock(phase.overtime) }
        if hovered || bar.isPaused || phase.finalStretch { return formatClock(phase.remaining) }
        return bar.end.formatted(date: .omitted, time: .shortened)
    }

    // percent is how much of the time is used, rounded down so it only reads 100% once it's finished.
    static func percent(_ phase: BarPhase) -> String {
        "\(Int(((1 - phase.fraction) * 100).rounded(.down)))%"
    }

    // control is one hover button. It's only drawn here; OverlayController handles the click.
    private func control(_ symbol: String, _ action: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9 * scale, weight: .heavy))
            .frame(width: 20 * scale, height: 20 * scale)
            .background(Circle().fill(Color.white.opacity(0.2)))
            .hitTarget("\(action):\(bar.id)")
    }
}

// TrackState is everything a bar's track is drawn from. The track only reschedules its animations
// when this changes, not on every label update.
struct TrackState: Equatable {
    var bar: Bar
    var scale: CGFloat

    var size: CGSize { Metrics.barSize(scale: scale) }
}

// BarTrack puts a TrackView in SwiftUI.
struct BarTrack: NSViewRepresentable {
    let state: TrackState

    func makeNSView(context: Context) -> TrackView { TrackView() }

    func updateNSView(_ view: TrackView, context: Context) {
        view.state = state
    }
}

// TrackView draws a bar's track with Core Animation, which runs the motion in the render server, so
// the app does no work per frame:
// - the fill empties in one linear animation over the time left, at a frame rate matched to how fast
//   it moves
// - at each checkpoint the colors burn a step toward ember red and the bar gives a soft pulse of size
//   and glow; the last checkpoint pulses harder and sends out a ring
// - in the last quarter, stripes drift through what's left
// - at zero the bar fills in its final ember color with a bigger pulse and a ring, then its glow
//   breathes until it's silenced
// It schedules all of this ahead from the bar's start and length whenever its state changes (started,
// paused, resumed, silenced, or resized), and again after the Mac wakes, since Core Animation's clock
// stops while it sleeps. A paused bar is drawn still.
final class TrackView: NSView {
    // Room around the bar for its glow and rings.
    static let margin: CGFloat = 30
    // Smooth motion for pulses and rings.
    private static let smooth = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
    private static let stripeSpacing: CGFloat = 14

    var state: TrackState? {
        didSet {
            if state != oldValue {
                needsLayout = true
            }
        }
    }

    private var built: (state: TrackState, size: CGSize)?
    private let content = CALayer()
    private let glow = CALayer()
    private let drop = CALayer()
    private let clip = CALayer()
    private let emptyStripes = CALayer()
    private let fillBox = CALayer()
    private let gradient = CAGradientLayer()
    private let highlight = CAGradientLayer()
    private let stripes = CALayer()
    private let outline = CAShapeLayer()
    private let ring = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(content)
        [drop, glow, clip, outline, ring].forEach(content.addSublayer)
        [emptyStripes, fillBox].forEach(clip.addSublayer)
        [gradient, highlight, stripes].forEach(fillBox.addSublayer)

        drop.shadowColor = NSColor.black.cgColor
        drop.shadowOpacity = 0.28
        glow.shadowOffset = .zero
        clip.masksToBounds = true
        fillBox.anchorPoint = CGPoint(x: 0, y: 0.5)
        fillBox.masksToBounds = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        highlight.colors = [NSColor.white.withAlphaComponent(0.16).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        highlight.startPoint = CGPoint(x: 0.5, y: 1)
        highlight.endPoint = CGPoint(x: 0.5, y: 0.5)
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.withAlphaComponent(0.12).cgColor
        outline.lineWidth = 1
        ring.fillColor = nil
        ring.opacity = 0

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
    }

    convenience init() {
        self.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // Clicks and drags go to the overlay's hosting view, which routes them itself.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        guard let state, built?.state != state || built?.size != bounds.size else { return }
        build(state, now: Date(), animated: true, pixelScale: window?.backingScaleFactor ?? 2)
    }

    // Redraw the stripes for a screen with a different pixel density.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        built = nil
        needsLayout = true
    }

    @objc private func didWake() {
        built = nil
        needsLayout = true
    }

    // still draws a track as it looks at a moment, at 2x, for snapshots.
    static func still(_ state: TrackState, at now: Date) -> CGImage {
        let size = CGSize(width: state.size.width + 2 * margin, height: state.size.height + 2 * margin)
        let view = TrackView(frame: CGRect(origin: .zero, size: size))
        view.build(state, now: now, animated: false, pixelScale: 2)
        let context = CGContext(
            data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.scaleBy(x: 2, y: 2)
        view.content.render(in: context)
        return context.makeImage()!
    }

    // live builds a track already animating, as if now fell at mediaTime, and hands back its layers for
    // rendering frames offline (see Demo).
    static func live(_ state: TrackState, at now: Date, mediaTime: CFTimeInterval) -> CALayer {
        let size = CGSize(width: state.size.width + 2 * margin, height: state.size.height + 2 * margin)
        let view = TrackView(frame: CGRect(origin: .zero, size: size))
        view.build(state, now: now, animated: true, pixelScale: 2, mediaTime: mediaTime)
        view.content.removeFromSuperlayer()
        return view.content
    }

    // build sets the track up as it stands at now, then, if animated, schedules everything still to
    // come, timed from mediaTime (the current media time unless given).
    private func build(
        _ state: TrackState, now: Date, animated: Bool, pixelScale: CGFloat, mediaTime: CFTimeInterval? = nil
    ) {
        built = (state, bounds.size)
        let bar = state.bar
        let s = state.scale
        let (w, h) = (state.size.width, state.size.height)
        let phase = BarPhase(bar: bar, now: now)
        func look(_ burn: Double) -> BarLook { BarLook(bar.color, burn: burn) }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for layer in [content, glow, clip, fillBox, gradient, stripes, ring] {
            layer.removeAllAnimations()
        }
        for layer in [content, glow, drop, clip, emptyStripes, fillBox, gradient, highlight, stripes, outline, ring] {
            layer.contentsScale = pixelScale
        }

        // Lay out the layers.
        content.frame = bounds
        let track = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        let capsule = Self.capsule(track)
        for layer in [drop, glow, outline, ring] {
            layer.frame = bounds
        }
        drop.shadowPath = capsule
        drop.shadowRadius = 4 * s
        drop.shadowOffset = CGSize(width: 0, height: -2 * s)
        glow.shadowPath = capsule
        outline.path = capsule
        ring.path = capsule
        ring.lineWidth = 2 * s
        clip.frame = track
        clip.cornerRadius = h / 2
        let stripeSpacing = Self.stripeSpacing * s
        emptyStripes.frame = clip.bounds
        emptyStripes.contents = Self.stripes(CGSize(width: w, height: h), spacing: stripeSpacing, alpha: 0.1, scale: pixelScale)
        fillBox.position = CGPoint(x: 0, y: h / 2)
        fillBox.bounds = CGRect(x: 0, y: 0, width: w * (phase.done ? 1 : phase.fraction), height: h)
        gradient.frame = CGRect(x: 0, y: 0, width: w, height: h)
        highlight.frame = gradient.frame
        // One spacing wider on each side, so drifting by a spacing loops seamlessly.
        stripes.frame = CGRect(x: -stripeSpacing, y: 0, width: w + 2 * stripeSpacing, height: h)
        stripes.contents = Self.stripes(stripes.bounds.size, spacing: stripeSpacing, alpha: 0.16, scale: pixelScale)

        // Show the moment.
        paint(look(phase.burn))
        stripes.opacity = phase.finalStretch ? 1 : 0
        content.transform = CATransform3DIdentity
        let glowLevel = phase.done ? (bar.silenced ? 0.35 : 0.6) : 0
        setGlow(glowLevel, scale: s)
        guard animated, !bar.isPaused else { return }

        // Schedule what's to come, timed from the bar's own clock.
        let t0 = mediaTime ?? content.convertTime(CACurrentMediaTime(), from: nil)
        let elapsed = bar.elapsed(at: now)
        func at(_ point: TimeInterval) -> CFTimeInterval { t0 + max(0, point - elapsed) }
        let end = at(bar.duration)
        let rings = (capsule, Self.capsule(track.insetBy(dx: -14 * s, dy: -14 * s)))

        if !phase.done {
            // Empty the fill, moving about a quarter point a frame.
            let shrink = CABasicAnimation(keyPath: "bounds.size.width")
            shrink.fromValue = w * phase.fraction
            shrink.toValue = 0
            shrink.beginTime = t0
            shrink.duration = phase.remaining
            let fps = Float(min(60, max(2, 4 * w / bar.duration)))
            shrink.preferredFrameRateRange = CAFrameRateRange(minimum: 1, maximum: fps, preferred: fps)
            hold(shrink)
            fillBox.add(shrink, forKey: "shrink")

            for (i, mark) in BarPhase.marks.enumerated() where mark * bar.duration > elapsed {
                let begin = at(mark * bar.duration)
                let last = i == BarPhase.marks.count - 1
                recolor(look(BarPhase.burns[i]), look(BarPhase.burns[i + 1]), at: begin, duration: 0.8, key: "mark\(i)")
                pulse(at: begin, grow: last ? 0.07 : 0.04, glow: last ? 1 : 0.6, from: glowLevel, scale: s, key: "mark\(i)")
                if last {
                    ripple(rings, at: begin, key: "mark\(i)")
                    fade(stripes, to: 1, at: begin, key: "in")
                }
            }

            // Drift the stripes through the last quarter.
            let driftStart = max(t0, at(BarPhase.marks[BarPhase.marks.count - 1] * bar.duration))
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = 0
            drift.toValue = stripeSpacing
            drift.duration = 1.2
            drift.beginTime = driftStart
            drift.repeatDuration = end - driftStart
            drift.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
            stripes.add(drift, forKey: "drift")

            // Fill in, in the final ember color, at zero.
            let settle = CABasicAnimation(keyPath: "bounds.size.width")
            settle.fromValue = 0
            settle.toValue = w
            settle.beginTime = end
            settle.duration = 0.5
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hold(settle)
            fillBox.add(settle, forKey: "settle")
            recolor(look(BarPhase.burns[BarPhase.burns.count - 1]), look(BarPhase.doneBurn), at: end, duration: 0.5, key: "done")
            fade(stripes, to: 0, at: end, key: "out")
        }
        guard !bar.silenced else { return }

        // Burst at zero, or right away for a bar that finished before the overlay saw it, then breathe
        // until silenced.
        let burst = phase.done ? t0 : end
        pulse(at: burst, grow: 0.1, glow: 1, from: phase.done ? glowLevel : 0, scale: s, key: "burst")
        ripple(rings, at: burst, key: "burst")
        breathe(from: burst + 1.2, scale: s)
    }

    // paint sets the track's colors.
    private func paint(_ look: BarLook) {
        gradient.colors = [look.brightColor.cgColor, look.tintColor.cgColor]
        clip.backgroundColor = look.emptyColor.cgColor
        glow.shadowColor = look.tintColor.cgColor
        ring.strokeColor = look.softColor.cgColor
    }

    // setGlow sets how much the track glows, 0 to 1.
    private func setGlow(_ level: Double, scale: CGFloat) {
        glow.shadowOpacity = Float(Self.glowOpacity(level))
        glow.shadowRadius = Self.glowRadius(level, scale: scale)
    }

    // glowOpacity and glowRadius turn a glow level, 0 to 1, into the glow's shadow.
    private static func glowOpacity(_ level: Double) -> Double { 0.2 + 0.6 * level }

    private static func glowRadius(_ level: Double, scale: CGFloat) -> CGFloat { (4 + 12 * level) * scale }

    // recolor changes every color from one look to another, starting at begin.
    private func recolor(_ from: BarLook, _ to: BarLook, at begin: CFTimeInterval, duration: CFTimeInterval, key: String) {
        func change(_ layer: CALayer, _ path: String, _ old: Any, _ new: Any) {
            let animation = CABasicAnimation(keyPath: path)
            animation.fromValue = old
            animation.toValue = new
            animation.beginTime = begin
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hold(animation)
            layer.add(animation, forKey: "\(path)-\(key)")
        }
        change(gradient, "colors", [from.brightColor.cgColor, from.tintColor.cgColor], [to.brightColor.cgColor, to.tintColor.cgColor])
        change(clip, "backgroundColor", from.emptyColor.cgColor, to.emptyColor.cgColor)
        change(glow, "shadowColor", from.tintColor.cgColor, to.tintColor.cgColor)
        change(ring, "strokeColor", from.softColor.cgColor, to.softColor.cgColor)
    }

    // pulse swells the bar by grow and brightens its glow to the given level, then settles back.
    private func pulse(at begin: CFTimeInterval, grow: Double, glow level: Double, from base: Double, scale: CGFloat, key: String) {
        let swell = CAKeyframeAnimation(keyPath: "transform.scale")
        swell.values = [1, 1 + grow, 1]
        swell.keyTimes = [0, 0.3, 1]
        swell.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        swell.beginTime = begin
        swell.duration = 0.7
        swell.preferredFrameRateRange = Self.smooth
        content.add(swell, forKey: "swell-\(key)")

        let opacity = CAKeyframeAnimation(keyPath: "shadowOpacity")
        opacity.values = [base, level, base].map(Self.glowOpacity)
        let radius = CAKeyframeAnimation(keyPath: "shadowRadius")
        radius.values = [base, level, base].map { Self.glowRadius($0, scale: scale) }
        let shine = CAAnimationGroup()
        shine.animations = [opacity, radius]
        for animation in [opacity, radius] {
            animation.keyTimes = [0, 0.2, 1]
            animation.duration = 1.2
        }
        shine.beginTime = begin
        shine.duration = 1.2
        shine.preferredFrameRateRange = Self.smooth
        glow.add(shine, forKey: "shine-\(key)")
    }

    // ripple sends a ring out from the bar.
    private func ripple(_ paths: (CGPath, CGPath), at begin: CFTimeInterval, key: String) {
        let spread = CABasicAnimation(keyPath: "path")
        spread.fromValue = paths.0
        spread.toValue = paths.1
        let fadeOut = CABasicAnimation(keyPath: "opacity")
        fadeOut.fromValue = 0.9
        fadeOut.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [spread, fadeOut]
        group.beginTime = begin
        group.duration = 0.9
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.preferredFrameRateRange = Self.smooth
        ring.add(group, forKey: "ripple-\(key)")
    }

    // breathe slowly brightens and dims the glow, over and over, from begin.
    private func breathe(from begin: CFTimeInterval, scale: CGFloat) {
        let opacity = CABasicAnimation(keyPath: "shadowOpacity")
        opacity.fromValue = Self.glowOpacity(0.35)
        opacity.toValue = Self.glowOpacity(0.9)
        let radius = CABasicAnimation(keyPath: "shadowRadius")
        radius.fromValue = Self.glowRadius(0.35, scale: scale)
        radius.toValue = Self.glowRadius(0.9, scale: scale)
        let group = CAAnimationGroup()
        group.animations = [opacity, radius]
        group.beginTime = begin
        group.duration = 1.25
        group.autoreverses = true
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
        glow.add(group, forKey: "breathe")
    }

    // fade fades a layer to an opacity at begin, and holds it there.
    private func fade(_ layer: CALayer, to opacity: Float, at begin: CFTimeInterval, key: String) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1 - opacity
        animation.toValue = opacity
        animation.beginTime = begin
        animation.duration = 0.5
        hold(animation)
        layer.add(animation, forKey: "fade-\(key)")
    }

    // hold keeps an animation's last value once it's done, so later steps pick up where it left off.
    // Steps on the same property are added in order, so each takes over from the last as it begins.
    private func hold(_ animation: CAAnimation) {
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
    }

    private static func capsule(_ rect: CGRect) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
    }

    // stripes draws white diagonal stripes at the given alpha into an image for a layer's contents.
    private static func stripes(_ size: CGSize, spacing: CGFloat, alpha: CGFloat, scale: CGFloat) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(CGColor(gray: 1, alpha: alpha))
        context.addPath(stripePath(in: CGRect(origin: .zero, size: size), spacing: spacing))
        context.fillPath()
        return context.makeImage()
    }

    // stripePath is diagonal stripes, half a spacing wide, across rect. It starts a stripe early so the
    // slant covers the left edge too.
    private static func stripePath(in rect: CGRect, spacing: CGFloat) -> CGPath {
        let path = CGMutablePath()
        var x = rect.minX - rect.height - spacing
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            path.addLine(to: CGPoint(x: x + rect.height + spacing / 2, y: rect.minY))
            path.addLine(to: CGPoint(x: x + spacing / 2, y: rect.maxY))
            path.closeSubpath()
            x += spacing
        }
        return path
    }
}
