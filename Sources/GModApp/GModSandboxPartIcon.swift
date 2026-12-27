import SwiftUI
import GModEngine

/// Small vector views of the built-in props. They use the same identifying
/// bands, braces, slots and colours as their in-world materials.
struct GModSandboxPartIcon: View {
    let kind: SourceSandboxKind

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 68, size.height / 40)
            context.translateBy(x: (size.width - 68 * scale) / 2, y: (size.height - 40 * scale) / 2)
            context.scaleBy(x: scale, y: scale)

            func color(_ rgb: UInt32) -> Color {
                Color(red: Double(rgb >> 16) / 255,
                      green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
            }

            func polygon(_ rgb: UInt32, _ points: [CGFloat]) {
                var path = Path()
                path.move(to: CGPoint(x: points[0], y: points[1]))
                for i in stride(from: 2, to: points.count, by: 2) {
                    path.addLine(to: CGPoint(x: points[i], y: points[i + 1]))
                }
                path.closeSubpath()
                context.fill(path, with: .color(color(rgb)))
            }

            func oval(_ rgb: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)),
                             with: .color(color(rgb)))
            }

            context.fill(Path(ellipseIn: CGRect(x: 10, y: 32, width: 48, height: 6)),
                         with: .color(.black.opacity(0.22)))
            switch kind {
            case .crate:
                polygon(0xE8B573, [15,8, 36,2, 53,8, 32,15])
                polygon(0x995837, [32,15, 53,8, 53,31, 32,38])
                polygon(0xB87948, [15,8, 32,15, 32,38, 15,31])
                polygon(0xE8B573, [15,8, 32,15, 32,18, 15,11])
                polygon(0xE8B573, [15,28, 32,35, 32,38, 15,31])
                polygon(0xE8B573, [15,27, 28,15, 31,17, 18,30])
                polygon(0xCD8C54, [33,15, 53,8, 53,11, 33,18])
                polygon(0xCD8C54, [33,35, 53,28, 53,31, 33,38])
                polygon(0xCD8C54, [34,18, 37,16, 52,28, 49,30])
                for x: CGFloat in [17,30,35,51] {
                    let y: CGFloat = (x == 17 || x == 51) ? 9 : 14
                    oval(0x46494E, x-1, y, 2, 2)
                    oval(0x46494E, x-1, y+20, 2, 2)
                }
            case .plank:
                polygon(0x9D6538, [3,23, 17,30, 17,35, 3,28])
                polygon(0xB67946, [17,30, 65,13, 65,18, 17,35])
                polygon(0xDBA260, [3,23, 51,6, 65,13, 17,30])
                for i: CGFloat in [0,39] {
                    let dy = i * 17 / 48
                    polygon(0x247F82, [6+i,22-dy, 9+i,21-dy, 23+i,28-dy, 20+i,29-dy])
                    polygon(0x15565F, [20+i,29-dy, 23+i,28-dy, 23+i,33-dy, 20+i,34-dy])
                }
            case .beam:
                polygon(0x953728, [3,29, 55,10, 65,14, 65,18, 13,37, 3,33])
                polygon(0xE16448, [3,29, 55,10, 65,14, 13,33])
                polygon(0xBA4934, [7,23, 59,4, 59,14, 7,33])
                polygon(0x913328, [3,22, 55,3, 65,7, 65,11, 13,30, 3,26])
                polygon(0xE16448, [3,22, 55,3, 65,7, 13,26])
                for i: CGFloat in [0,38] {
                    let dy = i * 19 / 52
                    polygon(0xF4B842, [8+i,20-dy, 12+i,19-dy, 22+i,23-dy, 18+i,24-dy])
                    polygon(0xFFC754, [18+i,24-dy, 22+i,23-dy, 22+i,34-dy, 18+i,35-dy])
                }
            case .panel:
                polygon(0x9AAFB8, [10,10, 52,2, 58,5, 16,13])
                polygon(0x56717A, [10,10, 16,13, 16,38, 10,35])
                polygon(0x256974, [16,13, 58,5, 58,30, 16,38])
                for i: CGFloat in [0,8,16,24,32] {
                    let dy = i * 8 / 42
                    polygon(0x42959B, [19+i,14-dy, 22+i,13.5-dy, 22+i,34-dy, 19+i,34.5-dy])
                }
                polygon(0xD4E6DC, [16,13, 58,5, 58,9, 16,17])
                polygon(0x78949B, [16,35, 58,27, 58,30, 16,38])
            case .block:
                polygon(0xA4ACAD, [10,14, 37,6, 58,13, 30,22])
                polygon(0x707E83, [10,14, 30,22, 30,36, 10,28])
                polygon(0x89989B, [30,22, 58,13, 58,27, 30,36])
                polygon(0x51616A, [17,14, 27,11, 40,16, 30,19])
                polygon(0x51616A, [31,10, 40,8, 52,12, 43,15])
            case .drum:
                oval(0x143E6C, 21, 30, 26, 9)
                polygon(0x2568AB, [21,6,47,6,47,34,21,34])
                polygon(0x1B508A, [40,7,47,5,47,34,40,37])
                for y: CGFloat in [10,25] {
                    oval(0x122E44, 20, y, 28, 8)
                    oval(0x327ABD, 20, y-2, 28, 8)
                }
                polygon(0xE9E5C9, [21,15, 26,17, 42,17, 47,15, 47,23, 42,25, 26,25, 21,23])
                polygon(0xF07E32, [34,16, 39,21, 34,26, 29,21])
                oval(0x173B5E, 20, 2, 28, 9)
                oval(0x69A3D9, 20, 1, 28, 8)
                oval(0x3475B1, 23, 2, 22, 6)
                oval(0xD4E6DC, 38, 3, 4, 2)
            }
        }
        .accessibilityHidden(true)
    }
}
