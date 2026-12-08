import Foundation
import TokenMeterCore

extension ClaudeCreditAmount {
    var displayText: String { displayText(strings: .chinese) }

    func displayText(strings: MenuBarStrings) -> String {
        value.formatted(.currency(code: currency).locale(strings.locale))
    }
}

struct AccountBalanceDisplay {
    let label: String
    let compact: String
    let full: String
    var help: String { "\(label) \(full)" }
}

extension AccountCredits {
    var displayBalance: AccountBalanceDisplay? { displayBalance(strings: .chinese) }

    func displayBalance(strings: MenuBarStrings) -> AccountBalanceDisplay? {
        let label = strings("账户余额", "Account balance")
        switch self {
        case .codex(.amount(let amount)) where amount > 0:
            let exact = amount.formatted(.number.precision(.fractionLength(0...38)).locale(strings.locale))
            let unit = strings("积分", amount == 1 ? "credit" : "credits")
            return AccountBalanceDisplay(
                label: label, compact: "\(UsageFormatter.creditAmount(amount)) \(unit)", full: "\(exact) \(unit)"
            )
        case .codex(.unlimited):
            return AccountBalanceDisplay(
                label: label, compact: strings("积分不限额", "Unlimited credits"), full: strings("无限额", "Unlimited")
            )
        case .codex(.available):
            let available = strings("有可用积分", "Credits available")
            return AccountBalanceDisplay(label: label, compact: available, full: available)
        case .claude(let prepaid?, _) where prepaid.value > 0:
            let amount = prepaid.displayText(strings: strings)
            return AccountBalanceDisplay(
                label: strings.quotaLabel("预付余额"), compact: strings("预付 \(amount)", "Prepaid \(amount)"), full: amount
            )
        case .codex(.amount), .codex(.noCredits), .codex(.unavailable), .claude:
            return nil
        }
    }
}
