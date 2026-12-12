import SwiftUI

/// Brand colours from docs/design/README.md.
extension Color {
    static let nimoInk = Color(red: 0x16 / 255, green: 0x18 / 255, blue: 0x1D / 255)
    static let nimoPaper = Color(red: 0xF6 / 255, green: 0xF7 / 255, blue: 0xF9 / 255)
    static let nimoCaret = Color(red: 0x2D / 255, green: 0xD4 / 255, blue: 0xB0 / 255)
    static let nimoCaretOnLight = Color(red: 0x0E / 255, green: 0x9F / 255, blue: 0x86 / 255)
    static let nimoGraphite = Color(red: 0x5B / 255, green: 0x62 / 255, blue: 0x70 / 255)
}

/// The Nimopad logo: a lowercase "n" followed by a text cursor.
/// Drawn in code (same geometry as docs/design/nimopad-icon-dark.svg), so it is sharp at any size.
struct NimoMark: View {
    var size: CGFloat = 128
    var dark = true
    var caretVisible = true

    var body: some View {
        Canvas { context, canvasSize in
            let s = canvasSize.width / 200
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }

            let background = Path(roundedRect: CGRect(x: 8 * s, y: 8 * s, width: 184 * s, height: 184 * s),
                                  cornerRadius: 42 * s, style: .continuous)
            context.fill(background, with: .color(dark ? .nimoInk : .nimoPaper))
            if !dark {
                context.stroke(background, with: .color(.black.opacity(0.12)), lineWidth: 1.5 * s)
            }

            var letter = Path()
            letter.move(to: p(56, 142)); letter.addLine(to: p(56, 72))
            letter.move(to: p(56, 100))
            letter.addCurve(to: p(89, 72), control1: p(56, 82), control2: p(70, 72))
            letter.addCurve(to: p(122, 104), control1: p(109, 72), control2: p(122, 85))
            letter.addLine(to: p(122, 142))
            context.stroke(letter, with: .color(dark ? .nimoPaper : .nimoInk),
                           style: StrokeStyle(lineWidth: 20 * s, lineCap: .round, lineJoin: .round))

            if caretVisible {
                let caret = Path(roundedRect: CGRect(x: 140 * s, y: 50 * s, width: 12 * s, height: 104 * s),
                                 cornerRadius: 6 * s)
                context.fill(caret, with: .color(dark ? .nimoCaret : .nimoCaretOnLight))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Nimopad logo")
    }
}

#Preview("Logo — dark and light") {
    HStack(spacing: 24) {
        NimoMark(size: 160)
        NimoMark(size: 160, dark: false)
        NimoMark(size: 32)
        NimoMark(size: 16)
    }
    .padding(32)
}
