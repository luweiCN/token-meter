import SwiftUI

struct CodexResetOverlay: ViewModifier {
    let model: MobileModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var displayed: CodexResetChoice?
    @State private var visible = false

    func body(content: Content) -> some View {
        let resets = model.codexResets
        let blocked = displayed != nil || resets.choice != nil
        content
            .disabled(blocked)
            .allowsHitTesting(!blocked)
            .accessibilityHidden(blocked)
            .overlay {
                if let choice = displayed {
                    GeometryReader { proxy in
                        ZStack(alignment: .bottom) {
                            Button(role: .cancel) { if resets.choice == choice { resets.cancel() } } label: {
                                Rectangle().fill(scheme == .dark ? Color.black.opacity(56 / 255) :
                                                    MeterColors.text.opacity(46 / 255))
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .ignoresSafeArea()
                            .accessibilityHidden(true)
                            .opacity(visible ? 1 : 0)

                            CodexResetConfirmation(choice: choice, cancel: resets.cancel) {
                                resets.confirm(choice, in: model)
                            }
                            .disabled(resets.choice != choice)
                            .frame(maxWidth: 420)
                            .padding(.horizontal, 12)
                            .padding(.top, 12)
                            .padding(.bottom, max(8, 24 - proxy.safeAreaInsets.bottom))
                            .offset(y: visible || reduceMotion ? 0 : 12)
                            .opacity(visible ? 1 : 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .onAppear {
                            withAnimation(.easeOut(duration: 0.2)) { visible = true }
                        }
                        .task(id: choice.id) {
                            try? await Task.sleep(for: .seconds(max(0, choice.deadline.timeIntervalSinceNow)))
                            if !Task.isCancelled { resets.expire(choice, in: model) }
                        }
                    }
                }
            }
            .onChange(of: resets.choice, initial: true) { _, choice in
                if let choice {
                    displayed = choice
                } else if let previous = displayed {
                    withAnimation(.easeIn(duration: 0.16), completionCriteria: .removed) {
                        visible = false
                    } completion: {
                        guard displayed == previous else { return }
                        displayed = nil
                        resets.restoredFocus = previous.key
                    }
                }
            }
            .onDisappear { resets.cancel() }
    }
}

private struct CodexResetConfirmation: View {
    let choice: CodexResetChoice
    let cancel: () -> Void
    let confirm: () -> Void

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid
    @AccessibilityFocusState private var titleFocused: Bool
    @FocusState private var cancelFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var valueSize = 14.0

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }
                    .scrollBounceBehavior(.basedOnSize)
            }
            ViewThatFits(in: .horizontal) {
                if !type.isAccessibilitySize {
                    HStack(spacing: 10) { actions }
                }
                VStack(spacing: 10) { actions }
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        }
        .foregroundStyle(MeterColors.text)
        .padding(.top, 20).padding(.horizontal, 18).padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CodexConfirmationSurface())
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, cancel)
        .task {
            await Task.yield()
            cancelFocused = true
            titleFocused = true
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("使用一张重置卡？"))
                    .font(.headline)
                    .frame(minHeight: 22, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                Text(tr("将消耗 1 张重置卡，无法撤销。"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(MeterColors.secondary)
                    .frame(minHeight: 20, alignment: .leading)
            }
            Rectangle().fill(MeterColors.secondary.opacity(scheme == .dark ? 66 / 255 : 50 / 255))
                .frame(height: 1).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                if !type.isAccessibilitySize { fields(stacked: false) }
                fields(stacked: true)
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
    }

    private func fields(stacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            field("person", tr("账号"), choice.accountName, stacked: stacked)
            field("desktopcomputer", tr("来源电脑"), choice.computer, stacked: stacked)
            field("clock", tr("本张到期"), MeterDate.cardStamp(choice.expiresAt, now: .now), stacked: stacked)
        }
    }

    private func field(_ icon: String, _ label: String, _ value: String, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 7) {
                Image(systemName: icon).resizable().scaledToFit().frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text(label).font(.footnote.weight(.medium))
            }
            .foregroundStyle(MeterColors.secondary)
            .frame(minHeight: 20)
            Text(value)
                .font(.system(size: valueSize, weight: .semibold))
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 20, alignment: stacked ? .leading : .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actions: some View {
        Button(role: .cancel, action: cancel) {
            actionLabel(tr("取消"))
        }
        .buttonStyle(ConfirmationButtonStyle(fill: solid ? MeterColors.raised :
                MeterColors.text.opacity(scheme == .dark ? 23 / 255 : 15 / 255), ink: MeterColors.text))
        .keyboardShortcut(.cancelAction)
        .focused($cancelFocused)
        Button(action: confirm) {
            actionLabel(tr("使用一张"))
        }
        .buttonStyle(ConfirmationButtonStyle(fill: MeterColors.primary, ink: MeterColors.onPrimary))
    }

    private func actionLabel(_ label: String) -> some View {
        ZStack {
            Text(tr("使用一张")).hidden().accessibilityHidden(true)
            Text(label)
        }
        .font(.headline)
        .fixedSize()
        .frame(minHeight: 22)
        .padding(.vertical, 12).padding(.horizontal, 14)
        .frame(minWidth: 46, maxWidth: .infinity, minHeight: 46)
        .contentShape(.capsule)
    }
}

private struct ConfirmationButtonStyle: ButtonStyle {
    let fill: Color
    let ink: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(ink)
            .background(fill.opacity(configuration.isPressed ? 0.85 : 1), in: .capsule)
    }
}

private struct CodexConfirmationSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        let panel = content.clipShape(shape)
        if solid {
            panel.background(MeterColors.canvas, in: shape)
                .overlay { shape.strokeBorder(MeterColors.edge, lineWidth: 1).allowsHitTesting(false) }
        } else if #available(iOS 26, *) {
            panel.glassEffect(.regular, in: shape)
        } else {
            let dark = scheme == .dark
            panel.background {
                shape.fill(.regularMaterial)
                    .overlay { shape.fill(MeterColors.canvas.opacity(dark ? 0.18 : 0.14)) }
                    .overlay { shape.strokeBorder(dark ? MeterColors.text.opacity(56 / 255) : .white.opacity(179 / 255)) }
                    .shadow(color: dark ? .black.opacity(89 / 255) : MeterColors.text.opacity(38 / 255), radius: 22, y: 8)
            }
        }
    }
}
