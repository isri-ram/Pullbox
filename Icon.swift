// Draws the app icon. Usage: icon <size> <out.png>
import SwiftUI
let px = Int(CommandLine.arguments[1])!, s = CGFloat(px)
struct Icon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: s * 0.17).fill(Color.onBright).frame(width: s * 0.76, height: s * 0.76).offset(x: s * 0.04, y: s * 0.04)
            RoundedRectangle(cornerRadius: s * 0.17).fill(Color.orange).frame(width: s * 0.76, height: s * 0.76)
                .overlay { RoundedRectangle(cornerRadius: s * 0.17).strokeBorder(Color.onBright, lineWidth: s * 0.035) }
            Star().fill(Color.coral).overlay { Star().stroke(Color.onBright, style: .init(lineWidth: s * 0.035, lineJoin: .round)) }.frame(width: s * 0.5, height: s * 0.54)
        }.frame(width: s, height: s)
    }
}
@main struct Main { @MainActor static func main() throws {
    let r = ImageRenderer(content: Icon())
    try NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
} }
