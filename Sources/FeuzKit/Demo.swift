import AppKit
import Metal
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

// Demo renders the README's demo as PNG frames, for `make demo` to encode as a GIF. Screen recording
// needs permissions and a live overlay, so it renders offscreen instead: real tracks (see
// TrackView.live) and real labels, in a scripted scene:
// - "feuz start 8s Tea" is typed into a terminal, and a Tea bar joins two running ones
// - the pointer hovers Deep work, showing its time left and buttons
// - Tea passes its checkpoints, counts down, and rings
// - the pointer clicks Done and Tea fades away, back where the loop starts
// Every frame is drawn by a CARenderer at its own media time, so Core Animation plays the tracks'
// scheduled animations exactly as it would on screen.
@MainActor
enum Demo {
    private static let fps = 20.0
    private static let length = 13.6
    // A bit more opaque than the default, so the bars read well in a small GIF.
    nonisolated private static let restingOpacity = 0.7
    private static let command = "feuz start 8s Tea"

    private static let pad: CGFloat = 40
    private static let terminal = CGRect(x: pad, y: 22, width: Metrics.barWidth, height: 30)
    private static let size = CGSize(width: Metrics.barWidth + 2 * pad, height: 224)
    // Room around the labels for their shadow.
    private static let labelPad: CGFloat = 4

    // When things happen, in seconds from the first frame.
    private enum Time {
        static let typing = 0.4
        static let perKey = 0.055
        static let enter = 1.75
        static let tea = 2.0
        static let click = 11.9
    }

    // render writes the frames to dir as 0000.png, 0001.png, and so on, at 2x.
    static func render(to dir: String) throws {
        let folder = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw FeuzError("no Metal device")
        }

        // Pin the clock to 9:41 so the labels read the same on every run. clock is the wall time at the
        // first frame, and m0 the media time.
        let teaStart = Calendar.current.date(bySettingHour: 9, minute: 41, second: 0, of: Date())!
        let clock = teaStart.addingTimeInterval(-Time.tea)
        let bars = [
            Bar(id: "deep", name: "Deep work", color: "blue", start: teaStart - 300, duration: 1500, sound: nil),
            Bar(id: "laundry", name: "Laundry", color: "purple", start: teaStart - 960, duration: 2400, sound: nil),
            Bar(id: "tea", name: "Tea", color: "green", start: teaStart, duration: 8, sound: nil),
        ]
        let m0: CFTimeInterval = 100

        // The renderer draws in pixels, so the scene, laid out in points, is scaled up 2x inside it.
        let pixels = CGSize(width: size.width * 2, height: size.height * 2)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: pixels)
        let scene = CALayer()
        scene.anchorPoint = .zero
        scene.bounds = CGRect(origin: .zero, size: size)
        scene.position = .zero
        scene.transform = CATransform3DMakeScale(2, 2, 1)
        root.addSublayer(scene)

        // The same dark backdrop as `make preview`.
        let background = CAGradientLayer()
        background.frame = scene.bounds
        background.colors = [
            NSColor(srgbRed: 0.10, green: 0.12, blue: 0.20, alpha: 1).cgColor,
            NSColor(srgbRed: 0.28, green: 0.17, blue: 0.33, alpha: 1).cgColor,
        ]
        background.startPoint = CGPoint(x: 0, y: 1)
        background.endPoint = CGPoint(x: 1, y: 0)
        scene.addSublayer(background)

        // The terminal the command is typed into.
        let shell = CALayer()
        shell.frame = terminal
        shell.cornerRadius = 8
        shell.backgroundColor = NSColor.black.withAlphaComponent(0.4).cgColor
        shell.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        shell.borderWidth = 1
        let prompt = CALayer()
        prompt.frame = shell.bounds
        prompt.contentsScale = 2
        shell.addSublayer(prompt)
        scene.addSublayer(shell)

        // Each bar is a group holding its live track and a layer for its labels, which are redrawn per
        // frame below. Tea's track is built when it starts, as the overlay would.
        var rows: [Row] = []
        for (i, bar) in bars.enumerated() {
            let slot = slot(i)
            let group = CALayer()
            group.frame = slot.insetBy(dx: -TrackView.margin, dy: -TrackView.margin)
            let starts = bar.id == "tea" ? Time.tea : 0
            let track = TrackView.live(
                TrackState(bar: bar, scale: 1), at: clock.addingTimeInterval(starts), mediaTime: m0 + starts
            )
            track.frame = group.bounds
            group.addSublayer(track)
            let labels = CALayer()
            labels.frame = CGRect(origin: .zero, size: slot.size)
                .offsetBy(dx: TrackView.margin, dy: TrackView.margin)
                .insetBy(dx: -labelPad, dy: -labelPad)
            labels.contentsScale = 2
            group.addSublayer(labels)
            scene.addSublayer(group)
            rows.append(Row(bar: bar, slot: slot, group: group, labels: labels))
        }

        // The pointer, pinned at its hot spot.
        let pointer = CALayer()
        let arrow = NSCursor.arrow
        pointer.contents = cgImage(arrow.image)
        pointer.contentsScale = 2
        pointer.bounds = CGRect(origin: .zero, size: arrow.image.size)
        pointer.anchorPoint = CGPoint(
            x: arrow.hotSpot.x / arrow.image.size.width, y: 1 - arrow.hotSpot.y / arrow.image.size.height
        )
        scene.addSublayer(pointer)

        // Where the pointer goes, and when: it idles beside the stack, hovers Deep work, then clicks Tea's
        // Done.
        let rest = CGPoint(x: size.width - 26, y: terminal.maxY + 14)
        let deep = CGPoint(x: rows[0].slot.minX + 96, y: rows[0].slot.midY - 2)
        let done = CGPoint(x: rows[2].slot.maxX - 26, y: rows[2].slot.midY - 2)
        let path = Path(stops: [
            (0, rest), (3.0, rest), (3.8, deep), (5.6, deep), (6.4, rest),
            (10.8, rest), (11.6, done), (12.5, done), (13.3, rest),
        ])

        // Render into a texture the CPU can read back.
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: Int(pixels.width), height: Int(pixels.height), mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw FeuzError("no texture") }
        let renderer = CARenderer(
            mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue, kCARendererColorSpace: space]
        )
        renderer.layer = root
        renderer.bounds = root.bounds

        // Labels only change on the second or on hover, so draw each version once.
        var labelCache: [String: CGImage] = [:]
        var promptCache: [String: CGImage] = [:]
        let frames = Int((length * fps).rounded())
        for frame in 0..<frames {
            // Labels update once a second, as the overlay's timeline does.
            let t = Double(frame) / fps
            let tick = clock.addingTimeInterval(t.rounded(.down))
            let at = path.point(at: t)

            // Set this frame's state without implicit animations; the tracks animate themselves.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for i in rows.indices {
                var row = rows[i]
                let phase = BarPhase(bar: row.bar, now: tick)
                var shown = 1.0
                var rise: CGFloat = 0
                // Tea slides in when started and fades out once Done is clicked.
                if row.bar.id == "tea" {
                    let entering = ease(t, from: Time.tea, over: 0.35)
                    let leaving = ease(t, from: Time.click + 0.1, over: 0.3)
                    shown = entering * (1 - leaving)
                    rise = 8 * (1 - entering)
                }
                // Like BarView: fully opaque while hovered or finished.
                let hovered = shown == 1 && row.slot.contains(at)
                row.fade(to: hovered || phase.done ? 1 : restingOpacity, at: t)
                row.group.opacity = Float(row.opacity(at: t) * shown)
                row.group.frame.origin.y = row.slot.minY - TrackView.margin + rise
                let key = "\(row.bar.id) \(tick.timeIntervalSince1970) \(hovered)"
                if labelCache[key] == nil {
                    labelCache[key] = render(
                        BarLabels(bar: row.bar, phase: phase, hovered: hovered).padding(labelPad)
                    )
                }
                row.labels.contents = labelCache[key]
                rows[i] = row
            }

            // Type the command a key at a time. The caret blinks while idle and goes once it's entered.
            let typed = command.prefix(max(0, Int((t - Time.typing) / Time.perKey)))
            let blinkOn = t.truncatingRemainder(dividingBy: 1) < 0.6
            let caret = t < Time.enter && (t < Time.typing || typed.count < command.count || blinkOn)
            let line = "\(typed)\(caret ? "▍" : "")"
            if promptCache[line] == nil {
                promptCache[line] = render(promptLine(String(typed), caret: caret))
            }
            prompt.contents = promptCache[line]

            // Press the pointer in briefly on the click.
            pointer.position = at
            let pressed = t >= Time.click && t < Time.click + 0.15
            pointer.transform = pressed ? CATransform3DMakeScale(0.85, 0.85, 1) : CATransform3DIdentity
            CATransaction.commit()
            CATransaction.flush()

            // Draw the frame, then wait for the GPU before reading it back.
            renderer.beginFrame(atTime: m0 + t, timeStamp: nil)
            renderer.addUpdate(renderer.bounds)
            renderer.render()
            renderer.endFrame()
            let fence = queue.makeCommandBuffer()
            fence?.commit()
            fence?.waitUntilCompleted()

            let url = folder.appendingPathComponent(String(format: "%04d.png", frame))
            try write(texture, space: space, to: url)
        }
        print(dir)
    }

    // slot is where the bar at index sits, counting down from the top.
    private static func slot(_ index: Int) -> CGRect {
        let top = size.height - pad - CGFloat(index) * (Metrics.barHeight + Metrics.spacing)
        return CGRect(x: pad, y: top - Metrics.barHeight, width: Metrics.barWidth, height: Metrics.barHeight)
    }

    // promptLine is the terminal's line, with what's been typed so far.
    private static func promptLine(_ typed: String, caret: Bool) -> some View {
        HStack(spacing: 0) {
            Text("~ % ").foregroundStyle(Color(red: 0.55, green: 0.85, blue: 0.6))
            Text(typed).foregroundStyle(Color.white.opacity(0.9))
            if caret {
                Text("▍").foregroundStyle(Color.white.opacity(0.7))
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .padding(.horizontal, 11)
        .frame(width: terminal.width, height: terminal.height)
    }

    // render draws a SwiftUI view at 2x.
    private static func render(_ view: some View) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage
    }

    // cgImage gets the 2x version of an image.
    private static func cgImage(_ image: NSImage) -> CGImage? {
        var rect = CGRect(origin: .zero, size: CGSize(width: image.size.width * 2, height: image.size.height * 2))
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    // write saves a rendered frame as a PNG.
    private static func write(_ texture: MTLTexture, space: CGColorSpace, to url: URL) throws {
        let (width, height) = (texture.width, texture.height)
        let bytesPerRow = width * 4
        var raw = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(&raw, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // The texture's rows run bottom to top; flip them for the image.
        var bytes = [UInt8](repeating: 0, count: raw.count)
        for row in 0..<height {
            let from = (height - 1 - row) * bytesPerRow
            bytes[row * bytesPerRow..<(row + 1) * bytesPerRow] = raw[from..<from + bytesPerRow]
        }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard
            let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent
            ),
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw FeuzError("couldn't write \(url.path)") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw FeuzError("couldn't write \(url.path)") }
    }

    // ease goes from 0 to 1 over duration from start, easing out.
    nonisolated private static func ease(_ t: Double, from start: Double, over duration: Double) -> Double {
        let x = min(1, max(0, (t - start) / duration))
        return 1 - (1 - x) * (1 - x)
    }

    // Row is one bar in the scene. Its opacity eases to each new target over 0.15s, like BarView's hover
    // animation.
    private struct Row {
        let bar: Bar
        let slot: CGRect
        let group: CALayer
        let labels: CALayer
        var from = Demo.restingOpacity
        var to = Demo.restingOpacity
        var changed = -1.0

        mutating func fade(to target: Double, at t: Double) {
            guard target != to else { return }
            from = opacity(at: t)
            to = target
            changed = t
        }

        func opacity(at t: Double) -> Double {
            from + (to - from) * Demo.ease(t, from: changed, over: 0.15)
        }
    }

    // Path is the pointer's route: it holds at each stop and eases in and out between stops.
    private struct Path {
        let stops: [(TimeInterval, CGPoint)]

        func point(at t: Double) -> CGPoint {
            guard let next = stops.firstIndex(where: { $0.0 > t }) else { return stops[stops.count - 1].1 }
            guard next > 0 else { return stops[0].1 }
            let (t0, a) = stops[next - 1]
            let (t1, b) = stops[next]
            let x = (t - t0) / (t1 - t0)
            let f = CGFloat(x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2)
            return CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
        }
    }
}
