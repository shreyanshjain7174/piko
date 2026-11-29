import SwiftUI
import PikoKit

/// The character: a soft round head, two oval eyes joined by a smile curve. One view for the app,
/// the Dynamic Island and the Lock Screen. The user's `PikoTint` picks the colour; the mood picks
/// only the expression. A plain `Canvas` with no animation, cheap enough for a Live Activity.
public struct PikoFace: View {
    public var mood: PikoMood
    public var tint: PikoTint

    public init(mood: PikoMood = .rest, tint: PikoTint = .white) {
        self.mood = mood
        self.tint = tint
    }

    public var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / Self.viewBox
            context.translateBy(x: (size.width - Self.viewBox * scale) / 2,
                                y: (size.height - Self.viewBox * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            Self.draw(Self.marks(for: mood), tint: tint, in: &context)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    /// Every mark is authored in a 100 × 100 box.
    nonisolated static let viewBox: CGFloat = 100

    /// The cornflower ring Piko wears while listening (#5ab9fc).
    nonisolated static let glowColor = Color(red: 0x5A / 255.0, green: 0xB9 / 255.0, blue: 0xFC / 255.0)
    nonisolated static let glowWidth: CGFloat = 7
    nonisolated static let glowBlur: CGFloat = 5

    /// One thing drawn on the face, already moved into place for its mood.
    struct Mark {
        enum Paint { case glow, head, shade, highlight, ink }
        enum Style: Equatable {
            case fill
            case stroke(CGFloat)
        }

        let path: Path
        let paint: Paint
        let style: Style

        /// How far the mark can reach, including half a stroke and the glow's blur.
        var reach: CGRect {
            switch style {
            case .fill: return path.boundingRect
            case .stroke(let width):
                let spread = width / 2 + (paint == .glow ? PikoFace.glowBlur : 0)
                return path.boundingRect.insetBy(dx: -spread, dy: -spread)
            }
        }
    }

    /// The face for one mood, in draw order: glow, head, shade, highlight, smile, eyes.
    nonisolated static func marks(for mood: PikoMood) -> [Mark] {
        let lift: CGFloat = mood == .done ? -2 : (mood == .sleepy ? 2 : 0)
        var place = CGAffineTransform.identity
        if mood == .thinking {
            place = CGAffineTransform(translationX: -50, y: -50)
                .concatenating(CGAffineTransform(rotationAngle: -6 * .pi / 180))
                .concatenating(CGAffineTransform(translationX: 50, y: 50))
        }
        place = place.concatenating(CGAffineTransform(translationX: 0, y: lift))

        func placed(_ path: Path) -> Path { path.applying(place) }

        let head = placed(Path(ellipseIn: CGRect(x: 8, y: 20, width: 84, height: 64)))
        var marks: [Mark] = []
        if mood == .listening {
            marks.append(Mark(path: head, paint: .glow, style: .stroke(glowWidth)))
        }
        marks.append(Mark(path: head, paint: .head, style: .fill))
        // Clipped to the head, so they can never reach past it.
        let shade = placed(Path(ellipseIn: CGRect(x: 0, y: 66, width: 100, height: 40)))
        marks.append(Mark(path: shade.intersection(head), paint: .shade, style: .fill))
        let highlight = placed(Path(ellipseIn: CGRect(x: 22, y: 26, width: 22, height: 10)))
        marks.append(Mark(path: highlight.intersection(head), paint: .highlight, style: .fill))

        let eyeY: CGFloat = 50, gap: CGFloat = 18
        // The smile first, so the eyes sit on top of it. Sleepy has none.
        if mood != .sleepy {
            var smile = Path()
            smile.move(to: CGPoint(x: 50 - gap, y: eyeY))
            smile.addQuadCurve(to: CGPoint(x: 50 + gap, y: eyeY),
                               control: CGPoint(x: 50, y: eyeY + (mood == .done ? 12 : 8)))
            marks.append(Mark(path: placed(smile), paint: .ink, style: .stroke(3)))
        }
        for side: CGFloat in [-1, 1] {
            let eyeX = 50 + side * gap
            switch mood {
            case .sleepy, .blink:
                var line = Path()
                line.move(to: CGPoint(x: eyeX - 6, y: eyeY))
                line.addLine(to: CGPoint(x: eyeX + 6, y: eyeY))
                marks.append(Mark(path: placed(line), paint: .ink, style: .stroke(4)))
            case .done:
                var arc = Path()
                arc.addArc(center: CGPoint(x: eyeX, y: eyeY + 2.5), radius: 6,
                           startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
                marks.append(Mark(path: placed(arc), paint: .ink, style: .stroke(4)))
            case .rest, .listening, .thinking:
                let height: CGFloat = mood == .listening ? 15 : 13
                let glance: CGFloat = mood == .thinking ? -2 : 0
                let eye = Path(ellipseIn: CGRect(x: eyeX - 6 + glance, y: eyeY - height / 2,
                                                 width: 12, height: height))
                marks.append(Mark(path: placed(eye), paint: .ink, style: .fill))
            }
        }
        return marks
    }

    static func draw(_ marks: [Mark], tint: PikoTint, in context: inout GraphicsContext) {
        for mark in marks {
            let shading: GraphicsContext.Shading = switch mark.paint {
            case .glow: .color(glowColor.opacity(0.9))
            case .head: .color(tint.faceFill)
            case .shade: .color(tint.shade.opacity(0.6))
            case .highlight: .color(.white.opacity(0.6))
            case .ink: .color(tint.ink)
            }
            switch (mark.paint, mark.style) {
            case (.glow, .stroke(let width)):
                context.drawLayer { layer in
                    layer.addFilter(.blur(radius: glowBlur))
                    layer.stroke(mark.path, with: shading, lineWidth: width)
                }
            case (_, .fill):
                context.fill(mark.path, with: shading)
            case (_, .stroke(let width)):
                context.stroke(mark.path, with: shading, style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
        }
    }
}

extension PikoTint {
    /// Piko's face colour: also the swatch where the user picks it.
    public var faceFill: Color {
        switch self {
        case .white:        Color(red: 0.98, green: 0.98, blue: 0.99)
        case .babyPink:     Color(red: 1.0, green: 0.82, blue: 0.87)
        case .butterYellow: Color(red: 1.0, green: 0.91, blue: 0.58)
        case .coolIndigo:   Color(red: 0.42, green: 0.48, blue: 0.86)
        }
    }

    /// The soft shadow along the bottom of the head.
    var shade: Color {
        switch self {
        case .white:        Color(red: 0.86, green: 0.87, blue: 0.90)
        case .babyPink:     Color(red: 0.96, green: 0.69, blue: 0.77)
        case .butterYellow: Color(red: 0.96, green: 0.80, blue: 0.40)
        case .coolIndigo:   Color(red: 0.33, green: 0.38, blue: 0.76)
        }
    }

    /// Eyes and smile: near-black, white on indigo.
    var ink: Color {
        self == .coolIndigo ? .white : Color(red: 0.08, green: 0.08, blue: 0.10)
    }
}

private struct PikoTintKey: EnvironmentKey {
    static let defaultValue = PikoTint.white
}

extension EnvironmentValues {
    /// The colour the user picked for Piko's face. Set once at the root of the app.
    public var pikoTint: PikoTint {
        get { self[PikoTintKey.self] }
        set { self[PikoTintKey.self] = newValue }
    }
}
