import AppKit
import SwiftUI

// Dynamite is the feuz mark: a tilted stick of dynamite with a curling fuse and a spark.
// The geometry lives in a 100×100 space and matches assets/feuz.svg and assets/feuz-mark.svg;
// change them together.
enum Dynamite {
    enum Style {
        // Single color with knocked-out bands, for the menu bar and small sizes.
        case template(Color)
        // Full color, for the app icon.
        case color
    }

    // Center of the mark's visible bounds, used to center it in a rect.
    private static let visualCenter = CGPoint(x: 51.5, y: 47.25)
    private static let stickTransform = CGAffineTransform(rotationAngle: 25 * .pi / 180)
        .concatenating(CGAffineTransform(translationX: 42, y: 62))
    private static let sparkCenter = CGPoint(x: 75.5, y: 13.5)

    private static var fuse: Path {
        var path = Path()
        path.move(to: CGPoint(x: 53.8, y: 36.6))
        path.addCurve(to: CGPoint(x: 64.5, y: 24), control1: CGPoint(x: 55.5, y: 29), control2: CGPoint(x: 61, y: 27.5))
        path.addCurve(to: CGPoint(x: 73, y: 14.5), control1: CGPoint(x: 68, y: 20.5), control2: CGPoint(x: 68, y: 16))
        return path
    }

    private static var stick: Path {
        Path(roundedRect: CGRect(x: -15, y: -28, width: 30, height: 56), cornerRadius: 10).applying(stickTransform)
    }

    private static var bands: Path {
        var path = Path()
        path.addRect(CGRect(x: -15, y: -18, width: 30, height: 5))
        path.addRect(CGRect(x: -15, y: 13, width: 30, height: 5))
        return path.applying(stickTransform)
    }

    private static var highlight: Path {
        Path(roundedRect: CGRect(x: -9, y: -22, width: 3.5, height: 44), cornerRadius: 1.75).applying(stickTransform)
    }

    private static func spark(outer: CGFloat, inner: CGFloat) -> Path {
        var path = Path()
        for i in 0..<8 {
            let angle = CGFloat(i) * .pi / 4 - .pi / 2
            let radius = i.isMultiple(of: 2) ? outer : inner
            let point = CGPoint(x: sparkCenter.x + cos(angle) * radius, y: sparkCenter.y + sin(angle) * radius)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    // draw paints the mark centered in rect, scaled to fit its shorter side.
    static func draw(in context: GraphicsContext, rect: CGRect, style: Style) {
        var ctx = context
        let k = min(rect.width, rect.height) / 100
        ctx.translateBy(x: rect.midX - visualCenter.x * k, y: rect.midY - visualCenter.y * k)
        ctx.scaleBy(x: k, y: k)

        switch style {
        case .template(let ink):
            // Bolder fuse and spark so they survive at 18pt.
            ctx.stroke(fuse, with: .color(ink), style: StrokeStyle(lineWidth: 6.5, lineCap: .round))
            ctx.drawLayer { layer in
                layer.fill(stick, with: .color(ink))
                layer.blendMode = .destinationOut
                layer.fill(bands, with: .color(.black))
            }
            ctx.fill(spark(outer: 12, inner: 3.4), with: .color(ink))

        case .color:
            // Fuse first so the stick covers where it starts.
            ctx.stroke(fuse, with: .color(Color(hex: 0xD9CBB0)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
            let across = (CGPoint(x: -15, y: 0).applying(stickTransform), CGPoint(x: 15, y: 0).applying(stickTransform))
            ctx.fill(stick, with: .linearGradient(
                Gradient(colors: [Color(hex: 0xFF7A6B), Color(hex: 0xE2324A)]), startPoint: across.0, endPoint: across.1
            ))
            ctx.fill(bands, with: .color(Color(hex: 0xB3233A)))
            ctx.fill(highlight, with: .color(.white.opacity(0.22)))
            let glow = Path(ellipseIn: CGRect(x: sparkCenter.x - 16, y: sparkCenter.y - 16, width: 32, height: 32))
            ctx.fill(glow, with: .radialGradient(
                Gradient(colors: [Color(hex: 0xFFD23F).opacity(0.55), Color(hex: 0xFFD23F).opacity(0)]),
                center: sparkCenter, startRadius: 0, endRadius: 16
            ))
            ctx.fill(spark(outer: 11, inner: 3), with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color(hex: 0xFFFBE6), location: 0),
                    .init(color: Color(hex: 0xFFD23F), location: 0.45),
                    .init(color: Color(hex: 0xFF9640), location: 1),
                ]),
                center: sparkCenter, startRadius: 0, endRadius: 11
            ))
        }
    }
}

// DynamiteMark shows the mark as a SwiftUI view.
struct DynamiteMark: View {
    var style: Dynamite.Style = .color

    var body: some View {
        Canvas { context, size in
            Dynamite.draw(in: context, rect: CGRect(origin: .zero, size: size), style: style)
        }
    }
}

// AppIconView is the full app icon: the color mark on a dark rounded square, laid out on the
// standard macOS icon grid (the square fills about 80% of the canvas).
struct AppIconView: View {
    var body: some View {
        Canvas { context, size in
            let k = size.width / 100
            let square = CGRect(x: 10 * k, y: 10 * k, width: 80 * k, height: 80 * k)
            let shape = Path(roundedRect: square, cornerRadius: 18 * k, style: .continuous)

            var shadow = context
            shadow.addFilter(.shadow(color: .black.opacity(0.3), radius: 1.5 * k, y: 0.8 * k))
            shadow.fill(shape, with: .color(.black))
            context.fill(shape, with: .linearGradient(
                Gradient(colors: [Color(hex: 0x2B3048), Color(hex: 0x151827)]),
                startPoint: CGPoint(x: 0, y: square.minY), endPoint: CGPoint(x: 0, y: square.maxY)
            ))
            context.stroke(
                Path(roundedRect: square.insetBy(dx: 0.25 * k, dy: 0.25 * k), cornerRadius: 17.75 * k, style: .continuous),
                with: .color(.white.opacity(0.08)), lineWidth: 0.5 * k
            )
            Dynamite.draw(in: context, rect: square.insetBy(dx: 12 * k, dy: 12 * k), style: .color)
        }
    }
}

@MainActor
enum Icons {
    // menuBarImage renders the template mark for the status item. macOS tints template images to
    // match the menu bar, so only the alpha matters.
    static func menuBarImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)
        if let rep = bitmap(DynamiteMark(style: .template(.black)), size: size, scale: 2) {
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        return image
    }

    // dot is a small filled circle in a bar's color, for menu rows.
    static func dot(_ color: String) -> NSImage {
        let (r, g, b) = Palette.rgb(color)
        return NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            NSColor(srgbRed: r, green: g, blue: b, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
    }

    // writeIconset renders every size an .iconset needs; iconutil turns the folder into AppIcon.icns.
    static func writeIconset(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = CGFloat(points * scale)
                guard let rep = bitmap(AppIconView(), size: NSSize(width: pixels, height: pixels), scale: 1),
                      let png = rep.representation(using: .png, properties: [:])
                else { throw FeuzError("cannot render the \(points)pt icon") }
                let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
                try png.write(to: dir.appendingPathComponent(name))
            }
        }
    }

    private static func bitmap(_ view: some View, size: NSSize, scale: CGFloat) -> NSBitmapImageRep? {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = size
        return rep
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
