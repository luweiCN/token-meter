import Foundation
import TokenMeterCore

extension ClaudeCreditAmount {
    var displayText: String {
        value.formatted(.currency(code: currency).locale(Locale(identifier: "zh_CN")))
    }
}

struct AccountBalanceDisplay {
    let label: String
    let compact: String
    let full: String
    var help: String { "\(label) \(full)" }
}

extension AccountCredits {
    var displayBalance: AccountBalanceDisplay? {
        switch self {
        case .codex(.amount(let amount)) where amount > 0:
            let exact = amount.formatted(.number.precision(.fractionLength(0...38)).locale(Locale(identifier: "zh_CN")))
            return AccountBalanceDisplay(
                label: "账户余额", compact: UsageFormatter.creditAmount(amount) + " 积分", full: exact + " 积分"
            )
        case .codex(.unlimited):
            return AccountBalanceDisplay(label: "账户余额", compact: "积分不限额", full: "无限额")
        case .codex(.available):
            return AccountBalanceDisplay(label: "账户余额", compact: "有可用积分", full: "有可用积分")
        case .claude(let prepaid?, _) where prepaid.value > 0:
            let amount = prepaid.displayText
            return AccountBalanceDisplay(label: "预付余额", compact: "预付 \(amount)", full: amount)
        case .codex(.amount), .codex(.noCredits), .codex(.unavailable), .claude:
            return nil
        }
    }
}
