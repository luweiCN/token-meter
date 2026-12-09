import AppKit
import Foundation
import TokenMeterCore
import UserNotifications

enum UsageNotificationAuthorizationState: Equatable {
    case unknown
    case notDetermined
    case denied
    case authorized
}

protocol UsageNotificationDelivering: AnyObject {
    func authorizationState() async -> UsageNotificationAuthorizationState
    func requestAuthorization() async -> UsageNotificationAuthorizationState
    func deliver(_ events: [UsageNotificationEvent], strings: MenuBarStrings)
    func openNotificationSettings()
}

final class UsageNotificationCenter: UsageNotificationDelivering {
    func authorizationState() async -> UsageNotificationAuthorizationState {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: Self.authorizationState(from: settings.authorizationStatus))
            }
        }
    }

    func requestAuthorization() async -> UsageNotificationAuthorizationState {
        await MainActor.run {
            NSApp.activate(ignoringOtherApps: true)
        }

        _ = try? await withCheckedThrowingContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: granted)
                }
            }
        } as Bool

        return await authorizationState()
    }

    func deliver(_ events: [UsageNotificationEvent], strings: MenuBarStrings) {
        for event in events {
            let content = Self.content(for: event, strings: strings)

            let request = UNNotificationRequest(
                identifier: "tokenmeter.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request)
        }
    }

    func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") else {
            return
        }

        NSWorkspace.shared.open(url)
    }

    static func content(for event: UsageNotificationEvent, strings: MenuBarStrings) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        switch event {
        case let .resetCreditsAdded(_, provider, added, total):
            content.title = strings("\(provider) 新增重置卡", "\(provider) reset cards added")
            content.body = strings("新增 \(added) 张，当前共 \(total) 张", "\(added) added · \(total) available")
        case let .resetCreditsConsumed(_, provider, removed, remaining):
            content.title = strings("\(provider) 重置卡减少", "\(provider) reset cards used or expired")
            content.body = strings("减少 \(removed) 张，剩余 \(remaining) 张", "\(removed) removed · \(remaining) remaining")
        case let .quotaRefreshed(_, provider, label):
            let metric = localizedMetricLabel(label, strings: strings)
            content.title = strings("\(provider) 额度已刷新", "\(provider) quota refreshed")
            content.body = strings("\(metric) 已恢复", "\(metric) is available again")
        case let .quotaDepleted(_, provider, label):
            let metric = localizedMetricLabel(label, strings: strings)
            content.title = strings("\(provider) 额度已用尽", "\(provider) quota depleted")
            content.body = strings("\(metric) 剩余 0%", "\(metric) has 0% remaining")
        case let .quotaThresholdCrossed(_, provider, label, used, threshold):
            let metric = localizedMetricLabel(label, strings: strings)
            content.title = strings("\(provider) 额度提醒", "\(provider) quota alert")
            content.body = strings("\(metric) 已用 \(used)%，已达 \(threshold)% 提醒阈值", "\(metric): \(used)% used · \(threshold)% alert threshold")
        }
        return content
    }

    private static func localizedMetricLabel(_ label: String, strings: MenuBarStrings) -> String {
        label.split(separator: " ", omittingEmptySubsequences: false).map { strings.quotaLabel(String($0)) }.joined(separator: " ")
    }

    private static func authorizationState(from status: UNAuthorizationStatus) -> UsageNotificationAuthorizationState {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .authorized, .provisional:
            return .authorized
        @unknown default:
            return .unknown
        }
    }
}
