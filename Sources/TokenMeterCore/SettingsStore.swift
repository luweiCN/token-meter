import Foundation

public final class SettingsStore {
    private let database: SQLiteDatabase
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(database: SQLiteDatabase) {
        self.database = database
    }

    public func importConfigIfNeeded(_ config: TokenMeterConfig) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            let count = try database.query("SELECT count(*) AS count FROM settings")[0].int("count") ?? 0
            guard count == 0 else {
                try database.execute("COMMIT")
                return
            }
            try set("menuBar.primaryProviderId", value: .text(config.menuBar.primaryProviderId ?? ""), version: 1, updatedBy: .importer)
            try set("scan.autoRefreshSeconds", value: .int(300), version: 1, updatedBy: .importer)
            try setJSON("filters.enabledAgentKinds", json: jsonString(LocalAgentKind.allCases.map(\.rawValue)), version: 1, updatedBy: .importer)
            for (index, provider) in config.providers.enumerated() {
                try database.execute(
                    """
                    INSERT OR REPLACE INTO provider_config_overrides(
                        provider_id,
                        enabled,
                        display_name,
                        menu_rank,
                        show_in_menu_bar,
                        show_in_charts
                    ) VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    [
                        .text(provider.id),
                        .int(provider.enabled ? 1 : 0),
                        .text(provider.displayName),
                        .int(Int64(index)),
                        .int(provider.type == .antigravity || provider.enabled ? 1 : 0),
                        .int(provider.enabled ? 1 : 0)
                    ]
                )
            }
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    public func snapshot() throws -> SettingsSnapshot {
        let version = try settingsVersion()
        let primaryProviderId = try settingString("menuBar.primaryProviderId")
        let autoRefreshSeconds = Int(try settingInt("scan.autoRefreshSeconds") ?? 300)
        let enabledAgentKinds = try settingStringArray("filters.enabledAgentKinds") ?? []
        let providerRows = try database.query(
            """
            SELECT provider_id, enabled, display_name, menu_rank, show_in_menu_bar, show_in_charts,
                   menubar_glyph_window, menubar_number_window, menubar_glyph_windows, menubar_number_windows,
                   show_plan_in_popover
            FROM provider_config_overrides
            ORDER BY menu_rank ASC, provider_id ASC
            """
        )
        let providerOverrides = providerRows.map { row in
            ProviderConfigOverride(
                providerId: row.string("provider_id") ?? "",
                enabled: row.int("enabled").map { $0 == 1 },
                displayName: row.string("display_name"),
                menuRank: row.int("menu_rank").map(Int.init),
                showInMenuBar: row.int("show_in_menu_bar").map { $0 == 1 },
                showInCharts: row.int("show_in_charts").map { $0 == 1 },
                menuBarGlyphWindow: row.string("menubar_glyph_window").flatMap(MenuBarWindowChoice.init(rawValue:)),
                menuBarNumberWindow: row.string("menubar_number_window").flatMap(MenuBarWindowChoice.init(rawValue:)),
                menuBarGlyphWindows: Self.windowLabels(from: row.string("menubar_glyph_windows")),
                menuBarNumberWindows: Self.windowLabels(from: row.string("menubar_number_windows")),
                showPlanInPopover: row.int("show_plan_in_popover").map { $0 == 1 }
            )
        }

        return SettingsSnapshot(
            version: version,
            menuBarPrimaryProviderId: primaryProviderId?.isEmpty == true ? nil : primaryProviderId,
            autoRefreshSeconds: autoRefreshSeconds,
            enabledAgentKinds: enabledAgentKinds,
            providerOverrides: providerOverrides,
            quotaUsedThresholdPercent: Int(try settingInt("notifications.quotaUsedThresholdPercent") ?? 0),
            menuBarAppearance: menuBarAppearance(),
            displayCurrency: (try? settingString("display.currency"))
                .flatMap(DisplayCurrency.init(rawValue:)) ?? .cny,
            codexResetAutoRedeemEnabled: (try? settingInt("codex.resetCredits.autoRedeemEnabled")) == 1,
            appLanguage: try database.query("SELECT app_language FROM app_settings WHERE id = 1")
                .first?.string("app_language").flatMap(AppLanguage.init(rawValue:)) ?? .system
        )
    }

    /// 窗口多选列（JSON 数组字符串）→ 标签列表；空/非法返回 nil。
    private static func windowLabels(from json: String?) -> [String]? {
        guard let json,
              let data = json.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [String],
              !array.isEmpty else {
            return nil
        }
        return array
    }

    /// 菜单栏外观 kv：缺失/非法一律回默认（未来加样式后回滚旧版也安全）。
    private func menuBarAppearance() -> MenuBarAppearanceSettings {
        func string(_ key: String) -> String? {
            (try? settingString(key)) ?? nil
        }
        func flag(_ key: String) -> Bool {
            (((try? settingInt(key)) ?? nil) ?? 1) != 0
        }
        return MenuBarAppearanceSettings(
            style: string("menubar.style").flatMap(MenuBarStyleId.init(rawValue:)) ?? .rings,
            showName: flag("menubar.showName"),
            showGlyph: flag("menubar.showGlyph"),
            showNumber: flag("menubar.showNumber"),
            usage: string("menubar.usage").flatMap(MenuBarUsageTail.init(rawValue:)) ?? .tok,
            windowOrder: string("menubar.windowOrder").flatMap(MenuBarWindowOrder.init(rawValue:)) ?? .longFirst,
            showPeakBadge: flag("menubar.showPeakBadge"),
            showPeakSection: flag("menubar.showPeakSection"),
            peakBadgeStyle: string("menubar.peakBadgeStyle").flatMap(PeakBadgeStyle.init(rawValue:)) ?? .dotWord,
            pinnedBalanceProviderId: string("menubar.pinnedBalanceProviderId").flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    public func setPinnedBalanceProvider(_ providerId: String?) throws {
        try set("menubar.pinnedBalanceProviderId", value: .text(providerId ?? ""), updatedBy: .swift)
    }

    public func setShowPlanInPopover(
        _ show: Bool?, for providerId: String, updatedBy: SettingsUpdatedBy = .swift
    ) throws {
        try database.execute("BEGIN IMMEDIATE")
        do {
            try database.execute(
                """
                INSERT INTO provider_config_overrides(provider_id, show_plan_in_popover)
                VALUES (?, ?) ON CONFLICT(provider_id) DO UPDATE
                SET show_plan_in_popover = excluded.show_plan_in_popover, updated_at = CURRENT_TIMESTAMP
                """,
                [.text(providerId), show.map { .int($0 ? 1 : 0) } ?? .null]
            )
            try set("providers.overridesUpdatedAt", value: .text(Date().ISO8601Format()), updatedBy: updatedBy)
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    public func apply(
        _ patch: SettingsPatch,
        expectedVersion: Int,
        updatedBy: SettingsUpdatedBy
    ) throws -> SettingsApplyRequest {
        guard patch.hasChanges else {
            throw SettingsStoreError.invalidValue("settings patch must change at least one setting")
        }
        let nextVersion = expectedVersion + 1

        try database.execute("BEGIN IMMEDIATE")
        do {
            let currentVersion = try settingsVersion()
            guard currentVersion == expectedVersion else {
                throw SettingsStoreError.staleVersion(expected: expectedVersion, actual: currentVersion)
            }
            if let primaryProviderId = patch.menuBarPrimaryProviderId {
                try set("menuBar.primaryProviderId", value: .text(primaryProviderId), version: nextVersion, updatedBy: updatedBy)
            }
            if let autoRefreshSeconds = patch.autoRefreshSeconds {
                guard autoRefreshSeconds >= 30 else {
                    throw SettingsStoreError.invalidValue("scan.autoRefreshSeconds must be >= 30")
                }
                try set("scan.autoRefreshSeconds", value: .int(Int64(autoRefreshSeconds)), version: nextVersion, updatedBy: updatedBy)
            }
            if let enabledAgentKinds = patch.enabledAgentKinds {
                try validateEnabledAgentKinds(enabledAgentKinds)
                try setJSON("filters.enabledAgentKinds", json: jsonString(enabledAgentKinds), version: nextVersion, updatedBy: updatedBy)
            }
            if let appLanguage = patch.appLanguage {
                try database.execute("UPDATE app_settings SET app_language = ? WHERE id = 1", [.text(appLanguage.rawValue)])
                // 保持 Electron 现有 max(version) 序列，语言值仅存在 app_settings。
                try setJSON("appSettings.revision", json: "null", version: nextVersion, updatedBy: updatedBy)
            }
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }

        return SettingsApplyRequest(requestedVersion: nextVersion, status: "pending")
    }

    private func settingsVersion() throws -> Int {
        Int(try database.query("SELECT coalesce(max(version), 0) AS version FROM settings")[0].int("version") ?? 0)
    }

    private func set(_ key: String, value: SQLiteValue, version: Int? = nil, updatedBy: SettingsUpdatedBy) throws {
        let valueJSON: String
        let valueType: String
        switch value {
        case let .text(text):
            valueJSON = jsonString(text)
            valueType = "string"
        case let .int(int):
            valueJSON = String(int)
            valueType = "int"
        case let .double(double):
            valueJSON = String(double)
            valueType = "int"
        case .null:
            valueJSON = "null"
            valueType = "json"
        }
        // 单项修改在写语句内分配版本，确保菜单栏与 Electron 并发写入时共用同一序列。
        try database.execute(
            """
            INSERT OR REPLACE INTO settings(key, value_json, value_type, version, updated_by)
            VALUES (?, ?, ?, coalesce(?, (SELECT coalesce(max(version), 0) + 1 FROM settings)), ?)
            """,
            [.text(key), .text(valueJSON), .text(valueType), version.map { .int(Int64($0)) } ?? .null, .text(updatedBy.rawValue)]
        )
    }

    private func setJSON(_ key: String, json: String, version: Int, updatedBy: SettingsUpdatedBy) throws {
        try database.execute(
            """
            INSERT OR REPLACE INTO settings(key, value_json, value_type, version, updated_by)
            VALUES (?, ?, ?, ?, ?)
            """,
            [.text(key), .text(json), .text("json"), .int(Int64(version)), .text(updatedBy.rawValue)]
        )
    }

    private func settingString(_ key: String) throws -> String? {
        guard let row = try database.query(
            "SELECT value_json, value_type FROM settings WHERE key = ?",
            [.text(key)]
        ).first else { return nil }
        guard row.string("value_type") == "string", let value = row.string("value_json") else {
            throw SettingsStoreError.invalidStoredValue(key)
        }
        do {
            return try decoder.decode(String.self, from: Data(value.utf8))
        } catch {
            throw SettingsStoreError.invalidStoredValue(key)
        }
    }

    private func settingInt(_ key: String) throws -> Int64? {
        guard let row = try database.query(
            "SELECT value_json, value_type FROM settings WHERE key = ?",
            [.text(key)]
        ).first else { return nil }
        guard row.string("value_type") == "int",
              let rawValue = row.string("value_json"),
              let value = Int64(rawValue) else {
            throw SettingsStoreError.invalidStoredValue(key)
        }
        return value
    }

    private func settingStringArray(_ key: String) throws -> [String]? {
        guard let row = try database.query(
            "SELECT value_json, value_type FROM settings WHERE key = ?",
            [.text(key)]
        ).first else { return nil }
        guard row.string("value_type") == "json", let value = row.string("value_json") else {
            throw SettingsStoreError.invalidStoredValue(key)
        }
        do {
            let values = try decoder.decode([String].self, from: Data(value.utf8))
            if key == "filters.enabledAgentKinds" {
                try validateEnabledAgentKinds(values)
            }
            return values
        } catch let error as SettingsStoreError {
            throw error
        } catch {
            throw SettingsStoreError.invalidStoredValue(key)
        }
    }

    private func validateEnabledAgentKinds(_ values: [String]) throws {
        let supported = Set(LocalAgentKind.allCases.map(\.rawValue))
        guard values.allSatisfy({ supported.contains($0) }) else {
            throw SettingsStoreError.invalidValue("filters.enabledAgentKinds contains unsupported agent kind")
        }
    }

    private func jsonString<T: Encodable>(_ value: T) -> String {
        let data = (try? encoder.encode(value)) ?? Data("null".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private func decodeStringArray(_ json: String) -> [String] {
        (try? decoder.decode([String].self, from: Data(json.utf8))) ?? []
    }
}
