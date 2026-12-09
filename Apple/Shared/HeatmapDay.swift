import SwiftUI

struct HeatmapDay: View {
    let label: String
    let reading: HeatmapReading
    var selected = false
    var today = false
    var compact = false
    var monochrome = false
    var rowHeight: CGFloat? = nil
    var calendarStyle = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: calendarStyle ? 6 : compact ? 5 : 7)
        let colors = Self.palette(for: reading, dark: scheme == .dark, monochrome: monochrome)
        Text(label)
            .font(.system(compact ? .caption2 : .caption, design: .monospaced))
            .lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth: .infinity, minHeight: rowHeight ?? (compact ? 18 : 34))
            .foregroundStyle(colors.ink)
            .background(colors.fill, in: shape)
            .overlay {
                switch reading {
                case .unread:
                    shape.strokeBorder(colors.ink, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                case .future where calendarStyle:
                    shape.strokeBorder(MeterColors.line.opacity(0.6))
                default:
                    EmptyView()
                }
            }
            .overlay {
                if calendarStyle && today {
                    shape.strokeBorder(MeterColors.token, lineWidth: 1.5)
                    if selected {
                        shape.inset(by: 2).stroke(MeterColors.title, lineWidth: 1)
                    }
                } else if selected || (compact && today) {
                    shape.strokeBorder(monochrome ? .primary : MeterColors.title, lineWidth: 1.5)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if today && !calendarStyle {
                    Circle().fill(colors.ink).frame(width: 4, height: 4).padding(compact ? 2 : 4)
                } else {
                    switch reading {
                    case .unknown:
                        Text("?").font(.system(size: compact ? 6 : 8, weight: .bold)).padding(3)
                    case .zero:
                        Capsule().frame(width: compact ? 4 : 7, height: 1).padding(4)
                    default:
                        EmptyView()
                    }
                }
            }
            .accessibilityHidden(true)
    }

    static func palette(for reading: HeatmapReading, dark: Bool, monochrome: Bool) -> (fill: Color, ink: Color) {
        let ink = monochrome ? Color.primary : MeterColors.muted
        switch reading {
        case .known(let tokens):
            if monochrome {
                let level = MeterPalette.activityBands.lastIndex { tokens >= $0.minimumTokens } ?? 0
                return (.primary.opacity(0.07 + 0.035 * Double(level)), ink)
            }
            return MeterColors.activity(tokens, dark: dark)
        case .zero:
            return (monochrome ? .primary.opacity(0.07) : MeterColors.raised, ink)
        case .future:
            return (.clear, ink.opacity(0.68))
        case .unread, .unknown:
            return (.clear, ink)
        }
    }
}
