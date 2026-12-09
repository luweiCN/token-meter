import Foundation

enum MobileLanguage: String, CaseIterable {
    case system
    case zhCN = "zh-CN"
    case en

    static let key = "mobile-language"

    static let defaults: UserDefaults = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TokenMeterAppGroup") as? String,
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil,
              let shared = UserDefaults(suiteName: group) else { return .standard }
        return shared
    }()

    static var current: Self {
        let value = defaults.string(forKey: key) ?? UserDefaults.standard.string(forKey: key)
        return value.flatMap(Self.init(rawValue:)) ?? .system
    }

    var isChinese: Bool {
        switch self {
        case .zhCN: true
        case .en: false
        case .system: Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        }
    }

    var locale: Locale { Locale(identifier: isChinese ? "zh_CN" : "en_US") }

    var title: String {
        switch self {
        case .system: tr("跟随系统")
        case .zhCN: "简体中文"
        case .en: "English"
        }
    }
}

enum MobileStrings {
    static var locale: Locale { MobileLanguage.current.locale }

    private static let english = Bundle.main.url(forResource: "en", withExtension: "lproj")

    static func resolve(_ value: String.LocalizationValue) -> String {
        let language = MobileLanguage.current
        let bundle = !language.isChinese ? english.map(LocalizedStringResource.BundleDescription.atURL) : nil
        let resource = LocalizedStringResource(value, table: language.isChinese ? nil : "Mobile", locale: language.locale, bundle: bundle ?? .main)
        return String(localized: resource)
    }
}

func tr(_ value: String.LocalizationValue) -> String { MobileStrings.resolve(value) }

func mobileText(_ chinese: String, _ english: String) -> String {
    MobileLanguage.current.isChinese ? chinese : english
}
