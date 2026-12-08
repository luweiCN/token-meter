import AppKit
import SwiftUI
import TokenMeterCore

/// 热力图悬浮详情用的独立浮窗窗口（AppKit 无边框透明窗口 + SwiftUI 内容）。
///
/// 为什么要独立窗口：详情卡 300pt 宽，而热力图贴在弹窗面板右缘，面板内既放不下、
/// 也越不出面板边界。独立窗口可以跟随悬浮的格子（鼠标）定位、超出面板显示，
/// 圆角和箭头全部自绘，不受系统 popover 样式限制。
@MainActor
final class HeatmapDetailPopover {
    static let shared = HeatmapDetailPopover()

    private var window: NSWindow?
    private var hosting: NSHostingView<AnyView>?
    private var anchor: NSPoint?

    private init() {}

    func show<Content: View>(
        below screenPoint: NSPoint,
        strings: MenuBarStrings,
        @ViewBuilder content: () -> Content
    ) {
        anchor = screenPoint
        let root = AnyView(content().environment(\.menuBarStrings, strings).environment(\.locale, strings.locale))
        if let hosting, let window {
            hosting.rootView = root
            window.contentView = hosting
            reposition(below: screenPoint)
            window.orderFront(nil)
            return
        }

        let hostingView = NSHostingView(rootView: root)
        hostingView.frame = NSRect(origin: .zero, size: hostingView.fittingSize)
        let window = NSWindow(
            contentRect: hostingView.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .popUpMenu
        window.contentView = hostingView
        self.hosting = hostingView
        self.window = window
        reposition(below: screenPoint)
        window.orderFront(nil)
    }

    func update<Content: View>(strings: MenuBarStrings, @ViewBuilder content: () -> Content) {
        guard window?.isVisible == true, let anchor else { return }
        show(below: anchor, strings: strings, content: content)
    }

    func hide() {
        anchor = nil
        window?.orderOut(nil)
    }

    /// 浮窗水平居中于鼠标（箭头因此指向被悬浮的格子），垂直在鼠标下方 8pt；
    /// 超出屏幕时水平收边、下方放不下时翻到鼠标上方。
    private func reposition(below point: NSPoint) {
        guard let window else { return }
        let size = window.contentView?.fittingSize ?? window.frame.size
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y - size.height - 8)

        // 多显示器：收边必须按鼠标所在的那块屏，不能用 NSScreen.main（否则三号屏
        // 上的浮窗会被夹回一号屏）。鼠标坐标与屏幕 frame 同为全局坐标（主屏左下原点）。
        let screen = NSScreen.screens.first { candidate in
            NSMouseInRect(point, candidate.frame, false)
        } ?? NSScreen.main
        if let screen {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            if origin.y < visible.minY {
                origin.y = point.y + 8
            }
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        }

        window.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}

struct HeatmapDayDetail: View {
    let dateLabel: String
    let activity: DayActivity?
    let models: [DailyModelSummary.Row]
    let devices: [DayDeviceUsage]
    let displayCurrency: DisplayCurrency
    let usdToCny: Double

    @Environment(\.menuBarStrings) private var strings
    @Environment(\.mbTheme) private var theme

    private static let width: CGFloat = 300

    var body: some View {
        let usage = activity.map(DailyUsage.init(activity:)) ?? .zero

        VStack(spacing: 0) {
            arrow
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(dateLabel)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.fg)

                    Spacer(minLength: 0)
                    cacheChip(usage.cacheUsage)
                }

                HStack(alignment: .top, spacing: 8) {
                    stat("Token", usage.tokenAmount.dailyText, color: theme.accentText)
                    stat(strings("API 等值", "API eq."), estimatedCost(usage), color: theme.cost)
                    if activity?.includesAllSessionCounts != false {
                        stat(strings(.sessions), "\(activity?.sessions ?? 0)", color: theme.fg)
                    }
                    stat(strings("事件", "Events"), "\(activity?.events ?? 0)", color: theme.fg)
                }

                Rectangle().fill(theme.border).frame(height: 1)

                if models.isEmpty {
                    Text(strings("当天无模型明细", "No model details for this day"))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.muted)
                        .padding(.vertical, 4)
                } else {
                    usageTable(strings(.models), rows: models, name: \.id, usage: \.usage)
                }

                if !devices.isEmpty {
                    Rectangle().fill(theme.border).frame(height: 1)
                    let table = usageTable(strings(.devices), rows: devices, name: \.name, usage: \.usage)
                    if devices.count > 6 {
                        ScrollView { table }
                            .frame(height: 140)
                    } else {
                        table
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(theme.border, lineWidth: 1))
        }
        .frame(width: Self.width, alignment: .leading)
    }

    private func cacheChip(_ cache: PromptCacheUsage) -> some View {
        Text(strings(.cacheHit) + " " + cache.percentText(strings: strings))
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .foregroundStyle(cache.hitRate == nil ? theme.fg2 : theme.okText)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(cache.hitRate == nil ? theme.surface2 : theme.tintOk, in: Capsule())
            .accessibilityLabel(cache.detail(strings: strings))
    }

    private func usageTable<Row: Identifiable>(
        _ title: String, rows: [Row], name: KeyPath<Row, String>, usage: KeyPath<Row, DailyUsage>
    ) -> some View {
        Grid(alignment: .trailing, horizontalSpacing: 6, verticalSpacing: 4) {
            GridRow {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Text("Token")
                Text(strings("API 等值", "API eq."))
                Text(strings("命中率", "Hit rate"))
            }
            .font(.system(size: 9.5))
            .foregroundStyle(theme.fg2)

            ForEach(rows) { row in
                let usage = row[keyPath: usage]
                let cache = usage.cacheUsage
                GridRow {
                    Text(verbatim: row[keyPath: name])
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: usage.tokenAmount.dailyText)
                        .foregroundStyle(theme.accentText)
                    Text(verbatim: estimatedCost(usage))
                        .foregroundStyle(theme.cost)
                    Text(verbatim: cache.percentText(strings: strings))
                        .foregroundStyle(cache.hitRate == nil ? theme.fg2 : theme.okText)
                        .accessibilityLabel(cache.detail(strings: strings))
                }
                .font(.system(size: 10.5, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(theme.fg2)
            }
        }
    }

    private func estimatedCost(_ usage: DailyUsage) -> String {
        usage.estimatedCost(currency: displayCurrency, usdToCny: usdToCny, strings: strings)
    }

    private var arrow: some View {
        let center = Self.width / 2
        let path = Path { path in
            path.move(to: CGPoint(x: center - 6, y: 6))
            path.addLine(to: CGPoint(x: center, y: 0))
            path.addLine(to: CGPoint(x: center + 6, y: 6))
        }
        return path.fill(theme.surface)
            .overlay(path.stroke(theme.border, lineWidth: 1))
            .frame(height: 6)
    }

    private func stat(_ label: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
