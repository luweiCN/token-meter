import SwiftUI

struct UsagePeriodMenu: View {
    @Binding var period: DeviceUsagePeriod
    let day: String
    @State private var editing = false

    var body: some View {
        Menu {
            Section { ForEach(DeviceUsagePeriod.presets.prefix(2), id: \.self, content: option) }
            Section { ForEach(DeviceUsagePeriod.presets.dropFirst(2), id: \.self, content: option) }
            Section {
                Button { editing = true } label: {
                    let isCustom = period.range(through: day)?.hasTime == true
                    optionTitle("自选时间范围", selected: isCustom)
                }
                if period != .today { Button("清除筛选", systemImage: "xmark.circle") { period = .today } }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "calendar")
                Text(period.title)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(MeterColors.token)
            .lineLimit(1)
            .frame(minHeight: 40)
            .contentShape(.rect)
        }
        .accessibilityLabel("统计范围")
        .accessibilityValue(period.range(through: day).flatMap { $0.hasTime ? $0.title : nil } ?? period.title)
        .sheet(isPresented: $editing) {
            UsageTimeRangeEditor(range: period.customRange(through: day)) { period = .custom($0) }
        }
    }

    private func option(_ value: DeviceUsagePeriod) -> some View {
        Button { period = value } label: {
            optionTitle(value.title, selected: value == period)
        }
    }

    private func optionTitle(_ title: String, selected: Bool) -> some View {
        Text(selected ? title + "  ✓" : title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct UsageTimeRangeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var range: UsageTimeRange
    @State private var secondsField: String?
    @State private var detent: PresentationDetent = .fraction(1.0 / 3)
    let apply: (UsageTimeRange) -> Void

    init(range: UsageTimeRange, apply: @escaping (UsageTimeRange) -> Void) {
        _range = State(initialValue: range)
        self.apply = apply
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                field("开始", instant: $range.start)
                field("结束", instant: $range.end)
                if range.start > range.end {
                    MeterMeta("结束时间需晚于或等于开始时间。", icon: "exclamationmark.circle")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar {
                Text("自选时间范围").accessibilityAddTraits(.isHeader)
                Spacer(minLength: 5)
                Button("应用") { apply(range); dismiss() }
                    .modifier(MeterAction(.link))
                    .disabled(range.start > range.end)
                    .accessibilityIdentifier("usage-time-apply")
            }
        }
        .presentationDetents([.fraction(1.0 / 3), .large], selection: $detent)
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .modifier(MeterSheetSurface())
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
            VStack(alignment: .leading, spacing: 5) {
                titleText
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        timePicker(title, minute: minute)
                        Spacer(minLength: 0)
                        secondsPicker(title, seconds: seconds)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        timePicker(title, minute: minute)
                        secondsPicker(title, seconds: seconds)
                    }
                }
            }
        }
        .modifier(MeterCard(hero: true, padding: 9))
    }

    private func timePicker(_ title: String, minute: Binding<Date>) -> some View {
        DatePicker("\(title)日期和时间", selection: minute, displayedComponents: [.date, .hourAndMinute])
            .datePickerStyle(.compact)
            .labelsHidden()
            .fixedSize()
            .environment(\.locale, UsageDay.displayLocale)
    }

    private func secondsPicker(_ title: String, seconds: Binding<Int>) -> some View {
        let isPresented = Binding(get: { secondsField == title }, set: { secondsField = $0 ? title : nil })
        return Button(String(format: "%02d 秒", seconds.wrappedValue)) { secondsField = title }
            .buttonStyle(.bordered)
            .tint(MeterColors.token)
            .fixedSize()
            .accessibilityLabel("\(title)秒数")
            .accessibilityValue("\(seconds.wrappedValue) 秒")
            .accessibilityIdentifier("usage-time-seconds-\(title == "开始" ? "start" : "end")")
            .popover(isPresented: isPresented) {
                VStack(spacing: 0) {
                    HStack {
                        Text("\(title)秒数").font(.subheadline.weight(.semibold))
                        Spacer(minLength: 12)
                        Button("完成") { secondsField = nil }.modifier(MeterAction(.link))
                            .accessibilityIdentifier("usage-time-seconds-done")
                    }
                    Picker("\(title)秒数", selection: seconds) {
                        ForEach(0..<60) { second in Text(String(format: "%02d 秒", second)).tag(second) }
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
