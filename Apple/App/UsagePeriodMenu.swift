import SwiftUI

struct UsagePeriodMenu: View {
    enum Host {
        case standalone, toolbar
    }

    @Binding var period: DeviceUsagePeriod
    let day: String
    var host: Host = .standalone
    var identifier: String? = nil
    @State private var editing = false

    var body: some View {
        let current = period.range(through: day).flatMap { $0.hasTime ? $0.title : nil } ?? period.title
        identified(menu(current: current))
            .sheet(isPresented: $editing) {
                UsageTimeRangeEditor(range: period.customRange(through: day)) { period = .custom($0) }
            }
    }

    @ViewBuilder
    private func identified<Content: View>(_ view: Content) -> some View {
        if let identifier {
            view.accessibilityIdentifier(identifier)
        } else {
            view
        }
    }

    private func menu(current: String) -> some View {
        Menu {
            Section { ForEach(DeviceUsagePeriod.presets.prefix(2), id: \.self, content: option) }
            Section { ForEach(DeviceUsagePeriod.presets.dropFirst(2), id: \.self, content: option) }
            Section {
                Button { editing = true } label: {
                    let isCustom = period.range(through: day)?.hasTime == true
                    optionTitle(tr("自选时间范围"), selected: isCustom)
                }
                if period != .today { Button(tr("清除筛选"), systemImage: "xmark.circle") { period = .today } }
            }
        } label: {
            if host == .toolbar, #available(iOS 26.0, *) {
                triggerLabel
                    .foregroundStyle(MeterColors.title)
            } else {
                triggerLabel
                    .padding(.horizontal, 10)
                    .frame(height: 44)
                    .modifier(MeterGlassSurface(shape: Capsule()))
                    .contentShape(Capsule())
            }
        }
        .accessibilityLabel(tr("统计范围"))
        .accessibilityValue(current)
    }

    private var triggerLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.system(size: 16, weight: .medium))
                .accessibilityHidden(true)
            Text(period.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(MeterColors.muted)
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func option(_ value: DeviceUsagePeriod) -> some View {
        Button { period = value } label: {
            optionTitle(value.title, selected: value == period)
        }
    }

    @ViewBuilder
    private func optionTitle(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
                .accessibilityLabel(title)
                .accessibilityAddTraits(.isSelected)
        } else {
            Text(title)
                .accessibilityLabel(title)
        }
    }
}

private struct UsageTimeRangeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var range: UsageTimeRange
    @State private var secondsField: String?
    @State private var detent: PresentationDetent = .fraction(1.0 / 3)
    @State private var narrow = false
    let apply: (UsageTimeRange) -> Void

    init(range: UsageTimeRange, apply: @escaping (UsageTimeRange) -> Void) {
        _range = State(initialValue: range)
        self.apply = apply
    }

    var body: some View {
        let invalid = range.start > range.end
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                field(tr("开始"), instant: $range.start)
                field(tr("结束"), instant: $range.end)
                if invalid {
                    MeterMeta(tr("结束时间需晚于或等于开始时间。"), icon: "exclamationmark.circle")
                }
            }
            .padding(.horizontal, narrow ? 12 : 16)
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar(metrics: .timeRange(narrow: narrow)) {
                Text(tr("自选时间范围"))
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { apply(range); dismiss() } label: {
                    Text(tr("应用"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(invalid ? MeterColors.muted : MeterColors.token)
                        .frame(minWidth: 48, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(invalid)
                .accessibilityIdentifier("usage-time-apply")
            }
        }
        .presentationDetents([.fraction(1.0 / 3), .large], selection: $detent)
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(26)
        .modifier(MeterSheetSurface())
        .onGeometryChange(for: Bool.self, of: { $0.size.width <= 350 }) { narrow = $0 }
    }

    private func field(_ title: String, instant: Binding<Date>) -> some View {
        let minute = Binding<Date>(get: { instant.wrappedValue }, set: { picked in
            let wholeMinute = (picked.timeIntervalSince1970 / 60).rounded(.down) * 60
            instant.wrappedValue = Date(timeIntervalSince1970: wholeMinute + Double(second(of: instant.wrappedValue)))
        })
        let seconds = Binding<Int>(get: { second(of: instant.wrappedValue) }, set: { next in
            instant.wrappedValue.addTimeInterval(Double(next - second(of: instant.wrappedValue)))
        })
        let titleText = Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                titleText.fixedSize()
                Spacer(minLength: 0)
                timePicker(title, minute: minute)
                secondsPicker(title, seconds: seconds)
            }
            VStack(alignment: .leading, spacing: 8) {
                titleText
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        timePicker(title, minute: minute)
                        Spacer(minLength: 0)
                        secondsPicker(title, seconds: seconds)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        timePicker(title, minute: minute)
                        secondsPicker(title, seconds: seconds)
                    }
                }
            }
        }
        .modifier(MeterCard(padding: 12, horizontalPadding: 13, radius: 15))
    }

    private func timePicker(_ title: String, minute: Binding<Date>) -> some View {
        DatePicker(tr("\(String(describing: title))日期和时间"), selection: minute, displayedComponents: [.date, .hourAndMinute])
            .datePickerStyle(.compact)
            .labelsHidden()
            .fixedSize()
            .environment(\.locale, UsageDay.displayLocale)
    }

    private func secondsPicker(_ title: String, seconds: Binding<Int>) -> some View {
        let isPresented = Binding(get: { secondsField == title }, set: { secondsField = $0 ? title : nil })
        return Button(String(format: tr("%02d 秒"), seconds.wrappedValue)) { secondsField = title }
            .buttonStyle(.bordered)
            .tint(MeterColors.token)
            .fixedSize()
            .accessibilityLabel(tr("\(String(describing: title))秒数"))
            .accessibilityValue(tr("\(String(describing: seconds.wrappedValue)) 秒"))
            .accessibilityIdentifier("usage-time-seconds-\(title == tr("开始") ? "start" : "end")")
            .popover(isPresented: isPresented) {
                VStack(spacing: 0) {
                    HStack {
                        Text(tr("\(String(describing: title))秒数")).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 12)
                        Button(tr("完成")) { secondsField = nil }.modifier(MeterAction(.link))
                            .accessibilityIdentifier("usage-time-seconds-done")
                    }
                    Picker(tr("\(String(describing: title))秒数"), selection: seconds) {
                        ForEach(0..<60) { second in Text(String(format: tr("%02d 秒"), second)).tag(second) }
                    }
                    .pickerStyle(.wheel)
                    .labelsHidden()
                    .frame(height: 150)
                }
                .padding(.horizontal, 13)
                .frame(width: 184)
                .presentationCompactAdaptation(.popover)
            }
    }

    private func second(of date: Date) -> Int { Calendar.current.component(.second, from: date) }
}
