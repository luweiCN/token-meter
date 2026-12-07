import SwiftUI

struct WidgetPreview: View {
    private enum Appearance: String, CaseIterable {
        case color = "全彩"
        case tinted = "系统着色"
        case lock = "锁屏"
    }

    private enum Size: String {
        case small = "小号", medium = "中号", large = "大号", circular = "圆形", rectangular = "矩形"

        var bounds: CGSize {
            switch self {
            case .small: CGSize(width: 158, height: 158)
            case .medium: CGSize(width: 338, height: 158)
            case .large: CGSize(width: 338, height: 354)
            case .circular: CGSize(width: 62, height: 62)
            case .rectangular: CGSize(width: 160, height: 62)
            }
        }

        var padding: CGFloat {
            switch self {
            case .circular: 4
            case .rectangular: 8
            default: 16
            }
        }
    }

    let model: MobileModel
    let layout: MobileLayout
    let open: (URL) -> Void

    @State private var appearance: Appearance = .color
    @State private var device: String?
    @State private var account: String?

    private static let example = UsageSnapshot.widgetExample(at: .now)
    private var showsExample: Bool { model.snapshot == nil && model.sources.isEmpty }

    var body: some View {
        MeterScroll(layout: layout) {
            MeterChoice(title: "预览外观", choices: Appearance.allCases, selection: $appearance, label: \.rawValue)
            if let snapshot = model.snapshot {
                options(snapshot)
            } else if showsExample {
                MeterBadge(title: "示例数据")
            }
            switch appearance {
            case .color, .tinted:
                MeterSection("主屏小组件")
                let layout = layout.stackMetrics ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                layout {
                    preview(.usage, size: .small, target: "今日摘要", item: device)
                    preview(.reset, size: .small, target: "额度窗口")
                }
                preview(.quota, size: .small, target: "额度窗口", item: account)
                preview(.usage, size: .medium, target: "今日摘要", item: device)
                preview(.topDays, size: .medium, target: "近七日趋势")
                preview(.quota, size: .medium, target: "额度", item: account)
                preview(.todayCost, size: .medium, target: "今日摘要")
                preview(.models, size: .medium, target: "模型排行")
                preview(.devices, size: .medium, target: "设备用量")
                preview(.topDays, size: .large, target: "近七日趋势")
                preview(.heatmap, size: .large, target: "用量日历")
            case .lock:
                MeterSection("锁屏小组件")
                HStack(alignment: .top, spacing: 16) {
                    preview(.circular, size: .circular, target: "额度窗口", item: account)
                    preview(.rectangular, size: .rectangular, target: "额度窗口", item: account)
                }
            }
        }
    }

    private func options(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("设备", selection: $device) {
                Text("全部设备").tag(nil as String?)
                ForEach(snapshot.report.devices) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.menu)
            Picker("账户", selection: $account) {
                let accounts = snapshot.report.quotaAccounts
                Text("全部账户").tag(nil as String?)
                ForEach(accounts) { quota in
                    let label = snapshot.report.quotaLabel(quota, among: accounts)
                    Text([quota.name, label].compactMap { $0 }.joined(separator: " · ")).tag(Optional(quota.id))
                }
            }
            .pickerStyle(.menu)
        }
        .modifier(MeterCard(padding: 6))
    }

    private func preview(_ kind: MeterWidgetKind, size: Size, target: String, item: String? = nil) -> some View {
        let compact = size == .small
        let snapshot = showsExample ? Self.example : model.widgetSnapshot
        let date = showsExample ? Self.example.receivedAt : Date.now
        return Button {
            if let url = kind.url(snapshot: model.snapshot, at: .now, item: item, compact: compact) { open(url) }
        } label: {
            VStack(alignment: kind.isLockScreen ? .center : .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: size == .circular ? 31 : size == .rectangular ? 14 : 22)
                    .fill(MeterColors.surface)
                    .aspectRatio(size.bounds.width / size.bounds.height, contentMode: .fit)
                    .frame(maxWidth: size.bounds.width)
                    .overlay {
                        MeterWidgetFace(kind: kind, snapshot: snapshot, date: date, item: item, compact: compact,
                                        large: size == .large, monochrome: appearance != .color)
                        .padding(size.padding)
                    }
                MeterMeta(kind.isLockScreen ? size.rawValue : "\(kind.title) · \(size.rawValue) → \(model.snapshot == nil ? "前往连接" : target)")
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("widget-\(kind.rawValue)-\(size.rawValue)")
    }
}
