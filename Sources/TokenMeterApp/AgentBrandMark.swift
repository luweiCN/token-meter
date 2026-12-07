#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

/// Agent 产品标。矢量图标可以分别指定亮暗配色。
enum AgentBrandIcon: Equatable {
    struct Mark: Equatable {
        var viewBox: CGRect
        var paths: [SVGMarkPath]
    }

    case vector(Mark)
    case raster(Data)

    private static let rasters = AgentBrandAssets.entries.compactMapValues { asset in
        asset.pngBase64.flatMap { Data(base64Encoded: $0) }
    }

    static func icon(for providerId: String) -> AgentBrandIcon? {
        guard let asset = AgentBrandAssets.entries[providerId] else { return nil }
        if let box = asset.viewBox, box.count == 4, let paths = asset.paths {
            let viewBox = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            return .vector(Mark(viewBox: viewBox, paths: paths))
        }
        return rasters[providerId].map(AgentBrandIcon.raster)
    }
}

struct SVGMarkPath: Equatable, Decodable {
    let path: Path
    let fillLight: UInt32
    let fillDark: UInt32
    let evenOdd: Bool

    private enum CodingKeys: String, CodingKey { case d, fillLight, fillDark, evenOdd }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        path = SVGPathParser.path(from: try fields.decode(String.self, forKey: .d))
        fillLight = try fields.decode(UInt32.self, forKey: .fillLight)
        fillDark = try fields.decode(UInt32.self, forKey: .fillDark)
        evenOdd = try fields.decode(Bool.self, forKey: .evenOdd)
    }
}

enum SVGPathParser {
    /// SVG path 的 M/L/H/V/C/Z（含相对写法）。这些产品标没有圆弧和二次曲线。
    static func path(from d: String) -> Path {
        var path = Path()
        let chars = Array(d)
        var index = 0
        var cx: CGFloat = 0
        var cy: CGFloat = 0
        var startX: CGFloat = 0
        var startY: CGFloat = 0
        var command: Character = " "

        func peek() -> Character? {
            index < chars.count ? chars[index] : nil
        }

        func skipSeparators() {
            while let char = peek(), char == "," || char.isWhitespace {
                index += 1
            }
        }

        func readNumber() -> CGFloat? {
            skipSeparators()
            let start = index
            guard index < chars.count else { return nil }
            if chars[index] == "+" || chars[index] == "-" { index += 1 }
            var sawDigit = false
            var sawDot = false
            var sawExponent = false
            while index < chars.count {
                let char = chars[index]
                if char.isNumber {
                    sawDigit = true
                    index += 1
                } else if char == "." && !sawDot && !sawExponent {
                    sawDot = true
                    index += 1
                } else if (char == "e" || char == "E"), sawDigit, !sawExponent {
                    sawExponent = true
                    index += 1
                    if index < chars.count, chars[index] == "+" || chars[index] == "-" {
                        index += 1
                    }
                } else {
                    break
                }
            }
            guard sawDigit, let value = Double(String(chars[start..<index])) else {
                index = start
                return nil
            }
            return CGFloat(value)
        }

        while index < chars.count {
            skipSeparators()
            guard index < chars.count else { break }
            if chars[index].isLetter {
                command = chars[index]
                index += 1
            } else if command == " " {
                break
            }

            switch command {
            case "Z", "z":
                path.closeSubpath()
                cx = startX
                cy = startY
                command = " "
            case "M", "m":
                let relative = command == "m"
                guard let rawX = readNumber(), let rawY = readNumber() else { return path }
                let x = relative ? cx + rawX : rawX
                let y = relative ? cy + rawY : rawY
                path.move(to: CGPoint(x: x, y: y))
                cx = x
                cy = y
                startX = x
                startY = y
                // 第一对坐标之后，多出来的数对是隐式 lineto。
                command = relative ? "l" : "L"
            case "L", "l":
                let relative = command == "l"
                guard let rawX = readNumber(), let rawY = readNumber() else { return path }
                let x = relative ? cx + rawX : rawX
                let y = relative ? cy + rawY : rawY
                path.addLine(to: CGPoint(x: x, y: y))
                cx = x
                cy = y
            case "H", "h":
                guard let raw = readNumber() else { return path }
                cx = command == "h" ? cx + raw : raw
                path.addLine(to: CGPoint(x: cx, y: cy))
            case "V", "v":
                guard let raw = readNumber() else { return path }
                cy = command == "v" ? cy + raw : raw
                path.addLine(to: CGPoint(x: cx, y: cy))
            case "C", "c":
                let relative = command == "c"
                guard let a = readNumber(), let b = readNumber(),
                      let c1 = readNumber(), let d1 = readNumber(),
                      let e = readNumber(), let f = readNumber() else { return path }
                let x1 = relative ? cx + a : a
                let y1 = relative ? cy + b : b
                let x2 = relative ? cx + c1 : c1
                let y2 = relative ? cy + d1 : d1
                let x = relative ? cx + e : e
                let y = relative ? cy + f : f
                path.addCurve(
                    to: CGPoint(x: x, y: y),
                    control1: CGPoint(x: x1, y: y1),
                    control2: CGPoint(x: x2, y: y2)
                )
                cx = x
                cy = y
            default:
                return path
            }
        }
        return path
    }
}

struct AgentBrandMark: View {
    let providerId: String
    var size: CGFloat = 14
    #if os(macOS)
    @Environment(\.mbTheme) private var theme
    #else
    @Environment(\.colorScheme) private var scheme
    #endif

    var body: some View {
        mark
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var assetID: String {
        switch providerId {
        case "claude", "claudeCode": "claude-code"
        case "antigravity": "antigravity-cli"
        case "opencode-go": "opencode"
        case "zhipu-http": "zhipu"
        case "qoder-cli", "qoder-desktop": "qoder"
        default: providerId
        }
    }

    private var dark: Bool {
        #if os(macOS)
        theme != .light
        #else
        scheme == .dark
        #endif
    }

    @ViewBuilder private var mark: some View {
        switch AgentBrandIcon.icon(for: assetID) {
        case .vector(let mark):
            VectorBrandMark(mark: mark, dark: dark)
        case .raster(let data):
            raster(data)
        case nil:
            #if os(macOS)
            Text(verbatim: "•")
                .font(.system(size: 12))
                .foregroundStyle(theme.muted)
            #else
            if let image = UIImage(named: assetID) {
                Image(uiImage: image).resizable().scaledToFit()
            }
            #endif
        }
    }

    @ViewBuilder private func raster(_ data: Data) -> some View {
        #if os(macOS)
        if let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
        }
        #else
        if let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit()
        }
        #endif
    }
}

private struct VectorBrandMark: View {
    let mark: AgentBrandIcon.Mark
    let dark: Bool

    var body: some View {
        Canvas { context, size in
            let box = mark.viewBox
            let scale = min(size.width / box.width, size.height / box.height)
            let dx = (size.width - box.width * scale) / 2
            let dy = (size.height - box.height * scale) / 2
            let transform = CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale,
                tx: dx - box.minX * scale,
                ty: dy - box.minY * scale
            )
            for item in mark.paths {
                let hex = dark ? item.fillDark : item.fillLight
                context.fill(
                    item.path.applying(transform),
                    with: .color(Color(
                        red: Double((hex >> 16) & 0xff) / 255,
                        green: Double((hex >> 8) & 0xff) / 255,
                        blue: Double(hex & 0xff) / 255
                    )),
                    style: FillStyle(eoFill: item.evenOdd)
                )
            }
        }
    }
}
