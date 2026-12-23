import SwiftUI

/// Neobrutalist palette and controls, taken from gitingest.com.
extension Color {
    static func duo(_ day: Int, _ night: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let page = duo(0xfffdf8, 0x171923), card = duo(0xfff4da, 0x262a3a), ink = duo(0x111827, 0xfbefd3), dim = duo(0x4b5563, 0xbdb7a8)
    static let line = duo(0x111827, 0xf3e4bf), shade = duo(0x111827, 0x6d6450), field = duo(0xe8f0fe, 0x12141c), tan = duo(0xebdbb7, 0x3b3f54)
    static let raised = duo(0xffffff, 0x30354a), redText = duo(0xc81e3a, 0xff8a98), coral = duo(0xfe4a60, 0xfe4a60)
    static let orange = duo(0xffc480, 0xffc480), mint = duo(0x7bee9f, 0x7bee9f), onBright = duo(0x111827, 0x111827)
}

extension View {
    func boxed(_ fill: Color, radius: CGFloat = 4, shadow: CGFloat = 0) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius).fill(Color.shade).offset(x: shadow, y: shadow)
            RoundedRectangle(cornerRadius: radius).fill(fill)
        }
        .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.line, lineWidth: 3).allowsHitTesting(false) }
    }
}

struct Chunky: ButtonStyle {
    var fill = Color.tan, text = Color.ink, main = false, square = false
    func makeBody(configuration c: Configuration) -> some View { Face(style: self, c: c) }

    struct Face: View {
        let style: Chunky, c: Configuration
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let bright = style.main || (hover && enabled)
            c.label
                .font(.system(size: style.main ? 16 : 14, weight: .medium))
                .foregroundStyle(bright ? Color.onBright : style.text)
                .padding(.horizontal, style.square ? 0 : style.main ? 22 : 13)
                .frame(minWidth: 36, minHeight: style.main ? 42 : 36)
                .boxed(bright ? .orange : style.fill, shadow: style.main ? (c.isPressed ? 1 : 4) : 0)
                .offset(x: style.main && c.isPressed ? 3 : 0, y: style.main && c.isPressed ? 3 : 0)
                .opacity(enabled ? 1 : 0.5)
                .contentShape(Rectangle())
                .onHover { hover = $0 }
        }
    }
}

struct Tick: ToggleStyle {
    func makeBody(configuration c: Configuration) -> some View {
        Button { c.isOn.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .black)).foregroundStyle(Color.onBright).opacity(c.isOn ? 1 : 0)
                    .frame(width: 22, height: 22).boxed(c.isOn ? .coral : .raised, radius: 3, shadow: 3)
                c.label
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: c.$isOn) { c.label } }
    }
}

struct IconButton: View {
    let icon: String, label: String, action: () -> Void
    init(_ icon: String, _ label: String, action: @escaping () -> Void) { self.icon = icon; self.label = label; self.action = action }
    var body: some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 14, weight: .bold)) }
            .buttonStyle(Chunky(square: true)).help(label).accessibilityLabel(label)
    }
}

struct Star: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), k = 0.16
        let tips = [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
        p.move(to: tips[0])
        for i in 1...4 {
            let a = tips[i - 1], b = tips[i % 4]
            p.addQuadCurve(to: b, control: CGPoint(x: c.x + (a.x + b.x - 2 * c.x) * k, y: c.y + (a.y + b.y - 2 * c.y) * k))
        }
        p.closeSubpath()
        return p
    }
}
