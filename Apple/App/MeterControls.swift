import SwiftUI

extension EnvironmentValues {
    @Entry var meterStaticRendering = false
    @Entry var meterInScrollContainer = false
    @Entry var meterIsScrolling = false
}

struct MeterCard: ViewModifier {
    static let cornerRadius: CGFloat = 15

    @Environment(\.colorSchemeContrast) private var contrast
    var hero = false
    var padding: CGFloat = 14
    var horizontalPadding: CGFloat? = nil
    var radius: CGFloat = Self.cornerRadius
    var border: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .padding(.vertical, padding)
            .padding(.horizontal, horizontalPadding ?? padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hero ? MeterColors.hero : MeterColors.surface, in: shape)
            .overlay {
                shape.strokeBorder(contrast == .increased ? MeterColors.muted : (border ?? (hero ? MeterColors.heroEdge : MeterColors.line)))
                    .allowsHitTesting(false)
            }
    }
}

struct MeterCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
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
    var label = tr("正在读取")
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
    var enlarged = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MeterColors.token)
                .frame(width: enlarged ? 26 : 24, height: enlarged ? 26 : 24)
                .background(MeterColors.selection, in: .rect(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(MeterColors.token))
            Text("TokenMeter").font(.system(size: enlarged ? 17 : 16, weight: .bold))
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

struct MeterFeedback<Shape: InsettableShape, Icon: View>: View {
    let title: String
    let tone: MeterTone
    let shape: Shape
    @ViewBuilder var icon: Icon

    var body: some View {
        HStack(spacing: 7) {
            icon
                .frame(width: 24, height: 24)
                .background(tone.fill, in: .circle)
                .foregroundStyle(tone.ink)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(MeterColors.title)
                .contentTransition(.opacity)
        }
        .padding(.leading, 5).padding(.trailing, 10).padding(.vertical, 4)
        .background(MeterColors.raised, in: shape)
        .overlay { shape.strokeBorder(tone.ink.opacity(0.25), lineWidth: 1) }
    }
}

struct MeterDrawerBarMetrics {
    var top: CGFloat
    var minHeight: CGFloat
    var bottom: CGFloat
    var leading: CGFloat
    var trailing: CGFloat
    var spacing: CGFloat = 8
    var dividerInset: CGFloat = 0

    static let regular = Self(top: 16, minHeight: 48, bottom: 8, leading: 16, trailing: 16)
    static let compact = Self(top: 14, minHeight: 48, bottom: 0, leading: 16, trailing: 16)
    static let editor = Self(top: 14, minHeight: 56, bottom: 0, leading: 16, trailing: 16)
    static let windowDetail = Self(top: 12, minHeight: 44, bottom: 4, leading: 16, trailing: 16, spacing: 9)
    static let resetSettings = Self(top: 12, minHeight: 48, bottom: 0, leading: 16, trailing: 9)

    static func timeRange(narrow: Bool) -> Self {
        let edge: CGFloat = narrow ? 12 : 16
        return Self(top: 14, minHeight: 49, bottom: 4, leading: edge, trailing: edge, spacing: 8, dividerInset: edge)
    }
}

struct MeterDrawerBar<Content: View>: View {
    var showsClose = true
    var metrics: MeterDrawerBarMetrics = .regular
    var reservesGrabber = true
    var solid = false
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: metrics.spacing) {
                content
                if showsClose {
                    Button(action: { dismiss() }) {
                        MeterRoundActionIcon(symbol: "xmark")
                    }
                    .buttonStyle(MeterGlassButtonStyle())
                    .accessibilityLabel(tr("关闭"))
                    .keyboardShortcut(.cancelAction)
                }
            }
            .font(.headline)
            .foregroundStyle(MeterColors.title)
            .frame(maxWidth: .infinity, minHeight: metrics.minHeight, alignment: .leading)
            .padding(.leading, metrics.leading)
            .padding(.trailing, metrics.trailing)
            .padding(.top, reservesGrabber ? metrics.top : 6)
            .padding(.bottom, metrics.bottom)
            MeterDivider()
                .padding(.horizontal, metrics.dividerInset)
        }
        .background {
            if solid || reduceTransparency {
                MeterColors.canvas.ignoresSafeArea(edges: .top)
            } else {
                Rectangle().fill(.regularMaterial)
                    .overlay(MeterColors.canvas.opacity(0.58))
                    .ignoresSafeArea(edges: .top)
            }
        }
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

struct MeterBadge: View {
    let title: String
    var tone: MeterTone = .neutral
    var icon: String? = nil
    var size: CGFloat? = nil
    var radius: CGFloat = 10
    var dot = false
    var ink: Color? = nil
    var compact = false

    var body: some View {
        HStack(spacing: 5) {
            if dot {
                Circle().fill(tone.ink).frame(width: 6, height: 6).accessibilityHidden(true)
            } else if let icon {
                Image(systemName: icon).accessibilityHidden(true)
            }
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .font(size.map { .system(size: $0, weight: .semibold) } ?? .caption2.weight(.semibold))
        .padding(.horizontal, compact ? 5 : size == nil || dot ? 8 : 6)
        .padding(.vertical, size == nil ? 4 : dot ? 3 : 2)
        .foregroundStyle(ink ?? tone.ink)
        .background {
            if size == nil { Capsule().fill(tone.fill) }
            else { RoundedRectangle(cornerRadius: radius).fill(tone.fill) }
        }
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
    enum Density {
        case standard, raised, compact
    }

    let title: String
    let choices: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var density: Density = .standard
    var scrollable = false

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var segmentHeight: CGFloat {
        switch density {
        case .standard: 34
        case .raised: 32
        case .compact: 24
        }
    }

    private var segmentFont: CGFloat {
        switch density {
        case .standard: scrollable ? 13 : 13.5
        case .raised: 12.5
        case .compact: 11.5
        }
    }

    private var segmentRadius: CGFloat { density == .compact ? 6 : 8 }

    private var trackRadius: CGFloat {
        switch density {
        case .standard: 11
        case .raised: 10
        case .compact: 8
        }
    }

    private var trackPadding: CGFloat { density == .standard ? 4 : 3 }
    private var horizontalPadding: CGFloat { scrollable ? 12 : density == .compact ? 9 : 8 }

    var body: some View {
        if type.isAccessibilitySize {
            picker
                .pickerStyle(.menu)
                .controlSize(.large)
                .frame(minHeight: 44)
        } else {
            Group {
                if scrollable {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) { segments }
                            .onChange(of: selection, initial: true) { previous, current in
                                withAnimation(reduceMotion || previous == current ? nil : .easeInOut(duration: 0.22)) {
                                    proxy.scrollTo(current, anchor: .center)
                                }
                            }
                    }
                } else {
                    segments
                }
            }
            .padding(trackPadding)
            .background(density == .standard ? MeterColors.surface : MeterColors.raised, in: .rect(cornerRadius: trackRadius))
            .overlay {
                if density == .standard {
                    RoundedRectangle(cornerRadius: trackRadius)
                        .strokeBorder(MeterColors.line)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
        }
    }

    private var segments: some View {
        HStack(spacing: 3) {
            ForEach(choices, id: \.self) { value in
                segment(value)
            }
        }
    }

    private func segment(_ value: Value) -> some View {
        let chosen = selection == value
        let shape = RoundedRectangle(cornerRadius: segmentRadius)
        let naturalWidth = density == .compact || scrollable
        return Button {
            selection = value
        } label: {
            Text(label(value))
                .font(.system(size: segmentFont, weight: chosen ? .semibold : .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: naturalWidth, vertical: false)
                .padding(.horizontal, horizontalPadding)
                .frame(maxWidth: naturalWidth ? nil : .infinity)
                .frame(height: segmentHeight)
                .foregroundStyle(chosen ? MeterColors.onPrimary : MeterColors.muted)
                .background {
                    if chosen {
                        shape.fill(MeterColors.primary)
                            .shadow(color: scheme == .light ? .black.opacity(0.07) : .clear, radius: 2, y: 1)
                    }
                }
                .overlay {
                    if chosen && scheme == .dark {
                        shape.strokeBorder(MeterColors.edge).allowsHitTesting(false)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            ForEach(choices, id: \.self) { value in
                Text(label(value)).tag(value)
            }
        }
    }
}

struct MeterGlassSurface<SurfaceShape: InsettableShape>: ViewModifier {
    let shape: SurfaceShape
    var prominent = false
    var loading = false
    var interactive = true

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var disabledAppearance: Bool { !enabled && !loading }

    @ViewBuilder
    func body(content: Content) -> some View {
        if disabledAppearance {
            content
                .foregroundStyle(MeterColors.muted)
                .background(MeterColors.raised, in: shape)
                .overlay {
                    shape.strokeBorder(MeterColors.line).allowsHitTesting(false)
                }
        } else if !reduceTransparency, #available(iOS 26.0, *) {
            let glass = (prominent ? Glass.regular.tint(MeterColors.primary) : Glass.regular).interactive(interactive)
            content
                .foregroundStyle(prominent ? MeterColors.onPrimary : MeterColors.title)
                .glassEffect(glass, in: shape)
        } else {
            content
                .foregroundStyle(prominent ? MeterColors.onPrimary : MeterColors.title)
                .background(prominent ? MeterColors.primary : MeterColors.surface, in: shape)
                .overlay {
                    shape.strokeBorder(prominent ? MeterColors.primary : MeterColors.edge)
                        .allowsHitTesting(false)
                }
        }
    }
}

struct MeterGlassButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if !reduceTransparency, #available(iOS 26.0, *) {
            configuration.label
        } else {
            configuration.label
                .opacity(configuration.isPressed ? 0.82 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }
}

struct MeterRoundActionIcon: View {
    let symbol: String
    var prominent = false
    var loading = false
    var interactive = true

    var body: some View {
        ZStack {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .opacity(loading ? 0 : 1)
            if loading {
                ProgressView()
                    .controlSize(.small)
                    .tint(prominent ? MeterColors.onPrimary : MeterColors.title)
            }
        }
        .frame(width: 18, height: 18)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(width: 44, height: 44)
        .modifier(MeterGlassSurface(shape: Circle(), prominent: prominent, loading: loading, interactive: interactive))
        .contentShape(Circle())
    }
}

struct MeterCapsuleActionLabel: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    var loading = false
    var horizontalPadding: CGFloat = 12
    var interactive = true

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                ZStack {
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .medium))
                        .opacity(loading ? 0 : 1)
                    if loading {
                        ProgressView()
                            .controlSize(.small)
                            .tint(prominent ? MeterColors.onPrimary : MeterColors.title)
                    }
                }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, horizontalPadding)
        .frame(minWidth: 44)
        .frame(height: 44)
        .fixedSize(horizontal: true, vertical: false)
        .modifier(MeterGlassSurface(shape: Capsule(), prominent: prominent, loading: loading, interactive: interactive))
        .contentShape(Capsule())
    }
}

struct MeterMenu<Content: View, Label: View>: View {
    let title: String
    var value: String? = nil
    var identifier: String? = nil
    @ViewBuilder var content: Content
    @ViewBuilder var label: Label

    var body: some View {
        label
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .overlay { menu }
    }

    @ViewBuilder private var menu: some View {
        // The system animates the clear trigger while the styled label stays in place.
        let trigger = Menu {
            content
        } label: {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(.rect)
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "")
        if let identifier {
            trigger.accessibilityIdentifier(identifier)
        } else {
            trigger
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
            .frame(minHeight: 44)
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
            .accessibilityValue(unknownTokens > 0 ? tr("\(String(describing: tokens.formatted(.number.locale(MobileStrings.locale)))) 已知 Token，含未知记录") : "\(tokens.formatted(.number.locale(MobileStrings.locale))) Token")
    }

    private var cost: some View {
        VStack(alignment: .leading, spacing: 4) {
            MeterValue(label: costLabel ?? tr("估算费用"),
                       value: UsageText.estimate(expense, unknown: unknownCost), color: MeterColors.cost)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    MeterAPIBadge()
                    unknownPrices
                }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) {
                    MeterAPIBadge()
                    unknownPrices
                }
            }
        }
    }

    @ViewBuilder
    private var unknownPrices: some View {
        if unknownCost > 0 {
            MeterBadge(title: UsageText.unpriced(unknownCost), tone: .warning)
        }
    }
}

struct MeterAPIBadge: View {
    var size: CGFloat? = nil

    var body: some View {
        Text(tr("API 等值"))
            .font(size.map { .system(size: $0, weight: .semibold) } ?? .caption2.weight(.semibold))
            .foregroundStyle(MeterColors.cost)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(MeterColors.costFill, in: .rect(cornerRadius: 4))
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

struct MeterInset: ViewModifier {
    var radius: CGFloat = 10
    var fill = MeterColors.raised
    var outlined = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content.background(fill, in: shape)
            .overlay { if outlined { shape.strokeBorder(MeterColors.line).allowsHitTesting(false) } }
    }
}

struct MeterFigure: View {
    let value: String
    let ink: Color
    let size: CGFloat

    var body: some View {
        Text(value)
            .font(.system(size: size, weight: .bold, design: .monospaced))
            .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.65)
    }
}

struct MeterDot: View {
    let ink: Color
    var size: CGFloat = 6

    var body: some View {
        Circle().fill(ink).frame(width: size, height: size).accessibilityHidden(true)
    }
}
