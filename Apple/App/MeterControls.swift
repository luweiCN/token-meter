import SwiftUI

extension EnvironmentValues {
    @Entry var meterStaticRendering = false
    @Entry var meterInScrollContainer = false
    @Entry var meterIsScrolling = false
}

struct MeterCard: ViewModifier {
    static let cornerRadius: CGFloat = 20

    @Environment(\.colorSchemeContrast) private var contrast
    var hero = false
    var padding: CGFloat = 15

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hero ? MeterColors.hero : MeterColors.surface, in: shape)
            .overlay {
                shape.strokeBorder(contrast == .increased ? MeterColors.muted : (hero ? MeterColors.heroEdge : MeterColors.line))
                    .allowsHitTesting(false)
            }
    }
}

struct MeterCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.99 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct MeterNumberMotion: ViewModifier {
    let value: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.meterStaticRendering) private var staticRendering
    @Environment(\.meterIsScrolling) private var isScrolling
    @State private var ready = false

    func body(content: Content) -> some View {
        let animate = !reduceMotion && !staticRendering && !isScrolling
        content
            .opacity(ready || !animate ? 1 : 0)
            .animation(animate ? .easeOut(duration: 0.2) : nil, value: ready)
            .contentTransition(animate ? .numericText() : .identity)
            .animation(animate ? .easeOut(duration: 0.26) : nil, value: value)
            .onAppear { ready = true }
            .onDisappear { ready = false }
    }
}

struct MeterScrollMotion: ViewModifier {
    @State private var isScrolling = false

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .environment(\.meterInScrollContainer, true)
                .environment(\.meterIsScrolling, isScrolling)
                .onScrollPhaseChange { _, phase in
                    if isScrolling != phase.isScrolling { isScrolling = phase.isScrolling }
                }
        } else {
            content
        }
    }
}

struct MeterEntrance<Content: View>: View {
    let duration: Double
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.meterStaticRendering) private var staticRendering
    @Environment(\.meterInScrollContainer) private var scrolls
    @State private var inView = false
    @State private var revealed = false

    var body: some View {
        let animate = !reduceMotion && !staticRendering
        trackVisibility(content(revealed || !animate ? 1 : 0))
            .task(id: inView && animate) {
                guard inView && animate && !revealed else { return }
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                withAnimation(.easeInOut(duration: duration)) { revealed = true }
            }
            .onDisappear {
                inView = false
                revealed = false
            }
    }

    @ViewBuilder
    private func trackVisibility(_ view: Content) -> some View {
        if #available(iOS 18, *), scrolls {
            view.onScrollVisibilityChange(threshold: 0.2) {
                if !revealed { inView = $0 }
            }
        } else {
            view.onAppear { inView = true }
        }
    }
}

struct MeterChartReveal: ViewModifier {
    func body(content: Content) -> some View {
        MeterEntrance(duration: 0.9) { progress in
            content.mask(alignment: .leading) {
                Rectangle().scaleEffect(x: progress, y: 1, anchor: .leading)
            }
        }
    }
}

struct MeterSkeleton: View {
    enum Shape {
        case summary, chart(CGFloat), rows(Int)
    }

    let shape: Shape
    var label = "正在读取"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.meterStaticRendering) private var staticRendering

    var body: some View {
        Group {
            if reduceMotion || staticRendering {
                placeholders
            } else {
                placeholders.phaseAnimator([false, true]) { content, atEnd in
                    content.overlay {
                        GeometryReader { geometry in
                            let width = geometry.size.width
                            let band = min(160, width * 0.45)
                            LinearGradient(
                                colors: [.clear, MeterColors.token.opacity(0.20), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: band, height: geometry.size.height)
                            .offset(x: atEnd ? width : -band)
                        }
                        .mask { placeholders }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                } animation: { atEnd in
                    atEnd ? .linear(duration: 1.65) : nil
                }
            }
        }
        .modifier(MeterCard())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityIdentifier("meter-skeleton")
    }

    private var placeholders: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch shape {
            case .summary:
                line(height: 12, width: 112)
                HStack(spacing: 18) {
                    metric
                    metric
                }
            case .chart(let height):
                line(height: 12, width: 96)
                HStack(alignment: .bottom, spacing: 11) {
                    ForEach([0.34, 0.52, 0.43, 0.71, 0.60, 0.85, 0.67], id: \.self) { fill in
                        line(height: height * fill)
                    }
                }
                .frame(height: height, alignment: .bottom)
            case .rows(let count):
                ForEach(0..<count, id: \.self) { _ in
                    HStack(spacing: 10) {
                        line(height: 14, width: 18)
                        line(height: 12)
                        Spacer(minLength: 15)
                        line(height: 12, width: 60)
                    }
                    .frame(minHeight: 26)
                }
            }
        }
    }

    private var metric: some View {
        VStack(alignment: .leading, spacing: 8) {
            line(height: 9, width: 55)
            line(height: 23)
        }
    }

    private func line(height: CGFloat, width: CGFloat? = nil) -> some View {
        RoundedRectangle(cornerRadius: min(height / 2, 5))
            .fill(MeterColors.selection)
            .frame(width: width, height: height)
    }
}

struct MeterBrand: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MeterColors.primary)
                .padding(5)
                .background(MeterColors.raised, in: .rect(cornerRadius: 6))
            Text("TokenMeter").font(.subheadline.weight(.bold))
        }
        .foregroundStyle(MeterColors.title)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityHidden(true)
    }
}

struct MeterHeading: View {
    let title: String
    var subtitle: String? = nil
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    heading
                    Spacer(minLength: 10)
                    if let detail { MeterMeta(detail) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    heading
                    if let detail { MeterMeta(detail) }
                }
            }
            if let subtitle { MeterMeta(subtitle) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heading: some View {
        Text(title).font(.title.weight(.semibold))
            .foregroundStyle(MeterColors.title)
            .accessibilityAddTraits(.isHeader)
    }
}

struct MeterSection<Accessory: View>: View {
    let title: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                accessory
            }
            VStack(alignment: .leading, spacing: 0) {
                heading
                accessory
            }
        }
        .frame(minHeight: 36, alignment: .leading)
    }

    private var heading: some View {
        Text(title).font(.headline).foregroundStyle(MeterColors.title)
            .accessibilityAddTraits(.isHeader)
    }
}

extension MeterSection where Accessory == EmptyView {
    init(_ title: String) { self.init(title: title) { EmptyView() } }
}

struct MeterMeta: View {
    let text: String
    var icon: String? = nil

    init(_ text: String, icon: String? = nil) {
        self.text = text
        self.icon = icon
    }

    var body: some View {
        Group {
            if let icon { Label(text, systemImage: icon) }
            else { Text(text) }
        }
        .font(.footnote)
        .foregroundStyle(MeterColors.muted)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct MeterDivider: View {
    var body: some View { Rectangle().fill(MeterColors.line).frame(height: 1).accessibilityHidden(true) }
}

struct MeterDrawerBar<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 9) { content }
            .font(.headline)
            .foregroundStyle(MeterColors.title)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .background {
                if reduceTransparency {
                    MeterColors.canvas.ignoresSafeArea(edges: .top)
                } else {
                    Rectangle().fill(.regularMaterial)
                        .overlay(MeterColors.canvas.opacity(0.58))
                        .ignoresSafeArea(edges: .top)
                }
            }
            .overlay(alignment: .bottom) { MeterDivider() }
    }
}

struct MeterSheetSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var tint: Double = 0.68

    func body(content: Content) -> some View {
        content.presentationBackground {
            if reduceTransparency {
                MeterColors.canvas
            } else {
                Rectangle().fill(.ultraThinMaterial)
                    .overlay(MeterColors.canvas.opacity(tint))
            }
        }
    }
}

enum MeterTone {
    case neutral, accent, warning, success, danger

    var ink: Color {
        switch self {
        case .neutral: MeterColors.muted
        case .accent: MeterColors.token
        case .warning: MeterColors.warning
        case .success: MeterColors.success
        case .danger: MeterColors.danger
        }
    }

    var fill: Color {
        switch self {
        case .neutral: MeterColors.raised
        case .accent: MeterColors.selection
        case .warning: MeterColors.warningFill
        case .success: MeterColors.successFill
        case .danger: MeterColors.dangerFill
        }
    }
}

struct MeterBadge: View {
    let title: String
    var tone: MeterTone = .neutral
    var icon: String? = nil

    var body: some View {
        Group {
            if let icon { Label(title, systemImage: icon) }
            else { Text(title) }
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .foregroundStyle(tone.ink)
        .background(tone.fill, in: .capsule)
    }
}

struct MeterIcon: View {
    let symbol: String
    var tone: MeterTone = .accent

    var body: some View {
        Image(systemName: symbol)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tone.ink)
            .frame(width: 34, height: 34)
            .background(tone.fill, in: .rect(cornerRadius: 10))
            .accessibilityHidden(true)
    }
}

struct MeterAction: ViewModifier {
    enum Kind { case primary, secondary, link }
    let kind: Kind
    @Environment(\.isEnabled) private var enabled

    init(_ kind: Kind = .primary) { self.kind = kind }

    @ViewBuilder
    func body(content: Content) -> some View {
        switch kind {
        case .link:
            content.buttonStyle(.plain)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MeterColors.token)
                .frame(minHeight: 44)
        case .primary:
            if #available(iOS 26.0, *) {
                filled(content).buttonStyle(.glassProminent)
            } else {
                filled(content).buttonStyle(.borderedProminent)
            }
        case .secondary:
            if #available(iOS 26.0, *) {
                content.buttonStyle(.glass).controlSize(.large)
            } else {
                content.buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    private func filled(_ content: Content) -> some View {
        content
            .controlSize(.regular)
            .tint(MeterColors.primary)
            .foregroundStyle(enabled ? MeterColors.onPrimary : MeterColors.muted)
    }
}

struct MeterNotice<Actions: View>: View {
    let title: String
    let message: String
    var tone: MeterTone = .neutral
    var icon: String = "info.circle"
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
                .foregroundStyle(tone.ink)
            Text(message).font(.footnote)
            actions
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.fill, in: .rect(cornerRadius: 16))
    }
}

extension MeterNotice where Actions == EmptyView {
    init(_ title: String, _ message: String, tone: MeterTone = .neutral, icon: String = "info.circle") {
        self.init(title: title, message: message, tone: tone, icon: icon) { EmptyView() }
    }
}

struct MeterChoice<Value: Hashable>: View {
    let title: String
    let choices: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var compact = false

    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        if type.isAccessibilitySize {
            picker.pickerStyle(.menu).controlSize(.large)
        } else {
            picker.pickerStyle(.segmented)
                .controlSize(compact ? .small : .large)
                .fixedSize(horizontal: compact, vertical: false)
                .frame(minHeight: compact ? 34 : 44)
        }
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            ForEach(choices, id: \.self) { value in
                Text(label(value)).tag(value)
            }
        }
    }
}

struct MeterMenuChoice<Value: Hashable>: View {
    let title: String
    let choices: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var symbol: String? = nil
    var breakAfter: Int? = nil
    var expands = false

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                if let breakAfter {
                    Section { options(choices.prefix(breakAfter)) }
                    Section { options(choices.dropFirst(breakAfter)) }
                } else {
                    options(choices[...])
                }
            }
        } label: {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(label(selection))
                    .minimumScaleFactor(0.82)
                    .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(MeterColors.token)
            .lineLimit(1)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
    }

    private func options(_ values: ArraySlice<Value>) -> some View {
        ForEach(values, id: \.self) { value in Text(label(value)).lineLimit(1).tag(value) }
    }
}

struct UsageMetrics: View {
    let tokens: Int64
    let expense: Int64
    let unknownTokens: Int64
    let unknownCost: Int64
    var tokenLabel = "Token"
    var costLabel: String? = nil
    var stacked = false
    var singleDay = false
    @Environment(\.dynamicTypeSize) private var type

    init(_ totals: UsageTotals, tokenLabel: String = "Token", costLabel: String? = nil, stacked: Bool = false, singleDay: Bool = false) {
        self.init(tokens: totals.tokens, expense: totals.costMicros, unknownTokens: totals.unknownTokens,
                  unknownCost: totals.unknownCost, tokenLabel: tokenLabel, costLabel: costLabel, stacked: stacked, singleDay: singleDay)
    }

    init(tokens: Int64, expense: Int64, unknownTokens: Int64, unknownCost: Int64,
         tokenLabel: String = "Token", costLabel: String? = nil, stacked: Bool = false, singleDay: Bool = false) {
        self.tokens = tokens
        self.expense = expense
        self.unknownTokens = unknownTokens
        self.unknownCost = unknownCost
        self.tokenLabel = tokenLabel
        self.costLabel = costLabel
        self.stacked = stacked
        self.singleDay = singleDay
    }

    var body: some View {
        if stacked || type.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                token
                cost
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                token
                MeterColors.line.frame(width: 1).accessibilityHidden(true)
                cost
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var token: some View {
        MeterValue(label: tokenLabel, value: UsageText.tokens(tokens, unknown: unknownTokens, singleDay: singleDay), color: MeterColors.token)
            .accessibilityValue(unknownTokens > 0 ? "\(tokens.formatted()) 已知 Token，含未知记录" : "\(tokens.formatted()) Token")
    }

    private var cost: some View {
        MeterValue(label: costLabel ?? (unknownCost > 0 && expense > 0 ? "已知估算费用" : "估算费用"),
                   value: UsageText.dollars(expense, unknown: unknownCost), color: MeterColors.cost)
    }
}

struct MeterValue: View {
    let label: String
    let value: String
    var color: Color = MeterColors.title
    var font: Font = .system(.title, design: .monospaced, weight: .medium)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MeterMeta(label)
            Text(value).font(font).lineLimit(1).minimumScaleFactor(0.68)
                .foregroundStyle(color)
                .modifier(MeterNumberMotion(value: value))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
