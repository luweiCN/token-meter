import Database from 'better-sqlite3';
import { afterEach, describe, expect, it } from 'vitest';

import { SettingsRepository } from './settingsRepository.js';

function memoryDb() {
  const db = new Database(':memory:');
  db.exec(`
    CREATE TABLE settings (
      key TEXT PRIMARY KEY,
      value_json TEXT NOT NULL,
      value_type TEXT NOT NULL CHECK (value_type IN ('string', 'int', 'bool', 'json')),
      version INTEGER NOT NULL,
      updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
      updated_by TEXT NOT NULL CHECK (updated_by IN ('swift', 'electron', 'migrator', 'importer'))
    );

    CREATE TABLE provider_config_overrides (
      provider_id TEXT PRIMARY KEY,
      enabled INTEGER CHECK (enabled IN (0,1)),
      display_name TEXT,
      menu_rank INTEGER,
      show_in_menu_bar INTEGER CHECK (show_in_menu_bar IN (0,1)),
      show_in_charts INTEGER CHECK (show_in_charts IN (0,1)),
      updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
    );

    INSERT INTO settings(key, value_json, value_type, version, updated_by) VALUES
      ('menuBar.primaryProviderId', '"codex"', 'string', 3, 'importer'),
      ('scan.autoRefreshSeconds', '300', 'int', 3, 'importer'),
      ('filters.enabledAgentKinds', '["claudeCode","codex"]', 'json', 3, 'importer');

    INSERT INTO provider_config_overrides(provider_id, enabled, display_name, menu_rank, show_in_menu_bar, show_in_charts) VALUES
      ('claude-code', 0, 'Claude Code', 2, 0, 1),
      ('codex', 1, 'Codex', 1, 1, 1);
  `);
  return db;
}

function settingRows(db: Database.Database) {
  return db
    .prepare('SELECT key, value_json, value_type, version, updated_by FROM settings ORDER BY key')
    .all() as Array<{
    key: string;
    value_json: string;
    value_type: string;
    version: number;
    updated_by: string;
  }>;
}

describe('SettingsRepository', () => {
  const openedDbs: Database.Database[] = [];

  afterEach(() => {
    for (const db of openedDbs.splice(0)) {
      db.close();
    }
  });

  function openRepo() {
    const db = memoryDb();
    openedDbs.push(db);
    return { db, repo: new SettingsRepository(db) };
  }

  it('keeps reset auto-use off until explicitly enabled and rejects non-boolean patches', () => {
    const { db, repo } = openRepo();
    expect(repo.get().codexResetAutoRedeemEnabled).toBe(false);
    repo.update({ codexResetAutoRedeemEnabled: true }, 3);
    expect(repo.get().codexResetAutoRedeemEnabled).toBe(true);
    repo.update({ codexResetAutoRedeemEnabled: false }, 4);
    expect(repo.get().codexResetAutoRedeemEnabled).toBe(false);
    for (const invalid of ['true', 1, null]) {
      expect(() => repo.update({ codexResetAutoRedeemEnabled: invalid }, 5)).toThrow(/must be a boolean/);
    }
    db.prepare("UPDATE settings SET value_json = 'true' WHERE key = 'codex.resetCredits.autoRedeemEnabled'").run();
    expect(repo.get().codexResetAutoRedeemEnabled).toBe(false);
  });

  it('migrates and persists each popover plan preference using the shared provider table', () => {
    const db = memoryDb();
    openedDbs.push(db);
    const repo = new SettingsRepository(db);
    const popoverSettings = () => Object.fromEntries(repo.get().providerOverrides.map(
      ({ providerId, showPlanInPopover }) => [providerId, showPlanInPopover]
    ));

    expect(popoverSettings()).toEqual({ codex: null, 'claude-code': null });
    expect(repo.update({ providerShowPlanInPopover: { codex: false, grok: true } }, 3).requestedVersion).toBe(4);
    expect(db.prepare('SELECT show_plan_in_popover FROM provider_config_overrides WHERE provider_id = ?')
      .get('codex')).toEqual({ show_plan_in_popover: 0 });
    expect(popoverSettings()).toEqual({ codex: false, 'claude-code': null, grok: true });
    expect(new SettingsRepository(db).get().providerOverrides).toEqual(repo.get().providerOverrides);
    expect(repo.update({ providerShowPlanInPopover: { codex: null } }, 4).requestedVersion).toBe(5);
    expect(popoverSettings().codex).toBeNull();
    expect(repo.get().providerOverrides.find(({ providerId }) => providerId === 'codex')?.displayName).toBe('Codex');
    expect(settingRows(db).find(({ key }) => key === 'providers.overridesUpdatedAt')?.version).toBe(5);
    expect(() => repo.update({ providerShowPlanInPopover: { codex: '0' } }, 5)).toThrow(/providerShowPlanInPopover/);
    expect(repo.get().version).toBe(5);
  });

  it('saves provider display names into overrides and bumps the settings version', () => {
    const { repo } = openRepo();

    const result = repo.update({ providerDisplayNames: { zhipu: 'GLM' } }, 3);
    expect(result).toEqual({ requestedVersion: 4, status: 'pending' });

    const snapshot = repo.get();
    expect(snapshot.version).toBe(4);
    expect(snapshot.providerOverrides.find((o) => o.providerId === 'zhipu')?.displayName).toBe('GLM');

    // 空串 = 清除自定义显示名，回落默认。
    repo.update({ providerDisplayNames: { zhipu: '' } }, 4);
    expect(repo.get().providerOverrides.find((o) => o.providerId === 'zhipu')?.displayName).toBeUndefined();
  });

  it('reads the Swift-compatible settings snapshot and provider overrides from SQLite', () => {
    const { repo } = openRepo();

    expect(repo.get()).toEqual({
      version: 3,
      menuBarPrimaryProviderId: 'codex',
      autoRefreshSeconds: 300,
      quotaUsedThresholdPercent: 0,
      codexResetAutoRedeemEnabled: false,
      menubarAppearance: {
        style: 'rings',
        showName: true,
        showGlyph: true,
        showNumber: true,
        usage: 'tok',
        windowOrder: 'longFirst',
        showPeakBadge: true,
        showPeakSection: true,
        peakBadgeStyle: 'dotWord'
      },
      appLanguage: 'system',
      displayCurrency: 'cny',
      enabledAgentKinds: ['claudeCode', 'codex'],
      providerOverrides: [
        {
          providerId: 'codex',
          enabled: true,
          displayName: 'Codex',
          menuRank: 1,
          showInMenuBar: true,
          showInCharts: true,
          showPlanInPopover: null
        },
        {
          providerId: 'claude-code',
          enabled: false,
          displayName: 'Claude Code',
          menuRank: 2,
          showInMenuBar: false,
          showInCharts: true,
          showPlanInPopover: null
        }
      ]
    });
  });

  it('matches Swift ordering when provider menu ranks are null', () => {
    const { db, repo } = openRepo();
    db.prepare(
      `INSERT INTO provider_config_overrides(provider_id, enabled, display_name, menu_rank, show_in_menu_bar, show_in_charts)
       VALUES ('unranked', 1, 'Unranked', NULL, 1, 1)`
    ).run();

    expect(repo.get().providerOverrides.map((override) => override.providerId)).toEqual([
      'unranked',
      'codex',
      'claude-code'
    ]);
  });

  it('rejects stale settings writes without mutating stored settings', () => {
    const { db, repo } = openRepo();
    const before = settingRows(db);

    expect(() => repo.update({ menuBarPrimaryProviderId: 'claude-code' }, 2)).toThrow(/stale/i);

    expect(settingRows(db)).toEqual(before);
  });

  it('bumps the version and writes changed settings with Swift-compatible value types and electron attribution', () => {
    const { db, repo } = openRepo();

    const result = repo.update(
      {
        menuBarPrimaryProviderId: 'claude-code',
        autoRefreshSeconds: 60,
        enabledAgentKinds: ['claudeCode', 'opencode', 'omp']
      },
      3
    );

    expect(result).toEqual({ requestedVersion: 4, status: 'pending' });
    expect(repo.get()).toMatchObject({
      version: 4,
      menuBarPrimaryProviderId: 'claude-code',
      autoRefreshSeconds: 60,
      enabledAgentKinds: ['claudeCode', 'opencode', 'omp']
    });
    expect(settingRows(db)).toEqual([
      {
        key: 'filters.enabledAgentKinds',
        value_json: '["claudeCode","opencode","omp"]',
        value_type: 'json',
        version: 4,
        updated_by: 'electron'
      },
      {
        key: 'menuBar.primaryProviderId',
        value_json: '"claude-code"',
        value_type: 'string',
        version: 4,
        updated_by: 'electron'
      },
      {
        key: 'scan.autoRefreshSeconds',
        value_json: '60',
        value_type: 'int',
        version: 4,
        updated_by: 'electron'
      }
    ]);
  });

  it('rejects empty patches without bumping the settings version', () => {
    const { repo } = openRepo();

    expect(() => repo.update({}, 3)).toThrow(/patch|change|empty/i);

    expect(repo.get().version).toBe(3);
  });

  it('rejects invalid renderer patch values without mutating stored settings', () => {
    const { db, repo } = openRepo();
    const before = settingRows(db);

    expect(() => repo.update({ autoRefreshSeconds: 29 }, 3)).toThrow(/autoRefreshSeconds|30/);
    expect(() => repo.update({ enabledAgentKinds: 'codex' } as never, 3)).toThrow(/enabledAgentKinds/);
    expect(() => repo.update({ menuBarPrimaryProviderId: 42 } as never, 3)).toThrow(/menuBarPrimaryProviderId/);
    expect(() => repo.update({ enabledAgentKinds: ['claudeCode', 'cursor'] }, 3)).toThrow(/enabledAgentKinds|cursor|unsupported/i);

    expect(settingRows(db)).toEqual(before);
  });

  it('accepts reasonix in enabledAgentKinds (parity with Swift defaults)', () => {
    const { repo } = openRepo();
    repo.update({ enabledAgentKinds: ['claudeCode', 'codex', 'opencode', 'omp', 'reasonix'] }, 3);
    expect(repo.get().enabledAgentKinds).toEqual(['claudeCode', 'codex', 'opencode', 'omp', 'reasonix']);
  });

  it('accepts grok in enabledAgentKinds', () => {
    const { repo } = openRepo();
    repo.update({ enabledAgentKinds: ['claudeCode', 'codex', 'opencode', 'omp', 'reasonix', 'dsh', 'grok'] }, 3);
    expect(repo.get().enabledAgentKinds).toEqual(['claudeCode', 'codex', 'opencode', 'omp', 'reasonix', 'dsh', 'grok']);
  });

  it('accepts Qwen Code, Qoder, and WorkBuddy in enabledAgentKinds', () => {
    const { repo } = openRepo();
    const kinds = ['claudeCode', 'qwenCode', 'qoder', 'workbuddy', 'antigravityCLI', 'geminiCLI'];
    repo.update({ enabledAgentKinds: kinds }, 3);
    expect(repo.get().enabledAgentKinds).toEqual(kinds);
  });

  it('stores provider enable flags into overrides and bumps the settings version', () => {
    const { repo } = openRepo();

    const result = repo.update({ providerEnabled: { zhipu: false } }, 3);

    expect(result).toEqual({ requestedVersion: 4, status: 'pending' });
    const zhipu = repo.get().providerOverrides.find((o) => o.providerId === 'zhipu');
    expect(zhipu?.enabled).toBe(false);
    expect(repo.get().version).toBe(4);

    repo.update({ providerEnabled: { zhipu: true } }, 4);
    expect(repo.get().providerOverrides.find((o) => o.providerId === 'zhipu')?.enabled).toBe(true);

    expect(() => repo.update({ providerEnabled: { zhipu: 'yes' } } as never, 5)).toThrow(/enabled/i);
  });

  it('stores the quota alert threshold, defaults it to 0, and validates its range', () => {
    const { repo } = openRepo();
    expect(repo.get().quotaUsedThresholdPercent).toBe(0);   // 未设置 = 告警关闭

    const result = repo.update({ quotaUsedThresholdPercent: 85 }, 3);
    expect(result.status).toBe('pending');
    expect(repo.get().quotaUsedThresholdPercent).toBe(85);

    repo.update({ quotaUsedThresholdPercent: 0 }, 4);       // 0 = 关闭，合法
    expect(repo.get().quotaUsedThresholdPercent).toBe(0);

    expect(() => repo.update({ quotaUsedThresholdPercent: 30 }, 5)).toThrow(/quotaUsedThresholdPercent/);
    expect(() => repo.update({ quotaUsedThresholdPercent: 101 }, 5)).toThrow(/quotaUsedThresholdPercent/);
    expect(() => repo.update({ quotaUsedThresholdPercent: 85.5 }, 5)).toThrow(/quotaUsedThresholdPercent/);
  });

  it('defaults display currency to cny, stores it, and validates its values', () => {
    const { repo } = openRepo();
    expect(repo.get().displayCurrency).toBe('cny');   // 未设置 = 人民币

    repo.update({ displayCurrency: 'usd' }, 3);
    expect(repo.get().displayCurrency).toBe('usd');

    repo.update({ displayCurrency: 'cny' }, 4);
    expect(repo.get().displayCurrency).toBe('cny');

    expect(() => repo.update({ displayCurrency: 'eur' } as never, 5)).toThrow(/displayCurrency/);
  });

  describe('menubar appearance settings', () => {
    it('returns defaults when nothing stored', () => {
      const { repo } = openRepo();
      expect(repo.get().menubarAppearance).toEqual({
        style: 'rings',
        showName: true,
        showGlyph: true,
        showNumber: true,
        usage: 'tok',
        windowOrder: 'longFirst',
        showPeakBadge: true,
        showPeakSection: true,
        peakBadgeStyle: 'dotWord'
      });
    });

    it('stores the peak badge switch and style and validates them', () => {
      const { repo } = openRepo();
      repo.update({ menubarShowPeakBadge: false, menubarPeakBadgeStyle: 'pill' }, 3);
      expect(repo.get().menubarAppearance.showPeakBadge).toBe(false);
      expect(repo.get().menubarAppearance.peakBadgeStyle).toBe('pill');

      repo.update({ menubarShowPeakBadge: true, menubarPeakBadgeStyle: 'word' }, 4);
      expect(repo.get().menubarAppearance.showPeakBadge).toBe(true);
      expect(repo.get().menubarAppearance.peakBadgeStyle).toBe('word');

      expect(() => repo.update({ menubarShowPeakBadge: 'yes' } as never, 5)).toThrow(/menubarShowPeakBadge/);
      expect(() => repo.update({ menubarPeakBadgeStyle: 'banner' } as never, 5)).toThrow(/menubarPeakBadgeStyle/);
    });

    it('persists the popover peak-hours section independently of the menu bar badge', () => {
      const { db, repo } = openRepo();
      repo.update({ menubarShowPeakSection: false }, 3);
      const restored = new SettingsRepository(db);
      expect(restored.get().menubarAppearance).toMatchObject({ showPeakSection: false, showPeakBadge: true });
      restored.update({ menubarShowPeakBadge: false }, 4);
      restored.update({ menubarShowPeakSection: true }, 5);
      expect(repo.get().menubarAppearance).toMatchObject({ showPeakSection: true, showPeakBadge: false });
      expect(() => repo.update({ menubarShowPeakSection: 'false' } as never, 6)).toThrow(/menubarShowPeakSection/);
    });

    it('adds menubar columns to a legacy overrides table (idempotent)', () => {
      // memoryDb 建的就是无 menubar 列的老表：构造 repo 即触发 ensure。
      const { db, repo } = openRepo();
      const again = new SettingsRepository(db); // 第二次构造不抛
      expect(again.get().providerOverrides).toEqual(repo.get().providerOverrides);
      const cols = db.prepare('PRAGMA table_info(provider_config_overrides)').all() as Array<{ name: string }>;
      expect(cols.map((c) => c.name)).toContain('menubar_glyph_window');
      expect(cols.map((c) => c.name)).toContain('menubar_number_window');
      // 老行数据保留
      expect(repo.get().providerOverrides.find((o) => o.providerId === 'codex')?.enabled).toBe(true);
    });

    it('applies menubar patch fields and bumps version', () => {
      const { repo } = openRepo();
      const result = repo.update(
        {
          menubarStyle: 'deck2',
          menubarShowName: false,
          menubarUsage: 'cost',
          menubarWindowOrder: 'shortFirst',
          providerMenubarVisible: { codex: false },
          providerGlyphWindow: { 'claude-code': 'both' },
          providerNumberWindow: { 'claude-code': 'short' }
        },
        3
      );
      expect(result).toEqual({ requestedVersion: 4, status: 'pending' });
      const snapshot = repo.get();
      expect(snapshot.version).toBe(4);
      expect(snapshot.menubarAppearance.style).toBe('deck2');
      expect(snapshot.menubarAppearance.showName).toBe(false);
      expect(snapshot.menubarAppearance.showGlyph).toBe(true);
      expect(snapshot.menubarAppearance.usage).toBe('cost');
      expect(snapshot.menubarAppearance.windowOrder).toBe('shortFirst');
      const codex = snapshot.providerOverrides.find((o) => o.providerId === 'codex');
      expect(codex?.showInMenuBar).toBe(false);
      const claude = snapshot.providerOverrides.find((o) => o.providerId === 'claude-code');
      expect(claude?.menubarGlyphWindow).toBe('both');
      expect(claude?.menubarNumberWindow).toBe('short');
    });

    it('rejects invalid enum values', () => {
      const { repo } = openRepo();
      expect(() => repo.update({ menubarStyle: 'holographic' }, 3)).toThrow(/menubarStyle/);
      expect(() => repo.update({ menubarUsage: 'gold' }, 3)).toThrow(/menubarUsage/);
      expect(() => repo.update({ providerGlyphWindow: { codex: 'weekly' } }, 3)).toThrow(/providerGlyphWindow/);
      expect(() => repo.update({ menubarWindowOrder: 'upsideDown' }, 3)).toThrow(/menubarWindowOrder/);
      expect(() => repo.update({ menubarShowGlyph: 1 }, 3)).toThrow(/menubarShowGlyph/);
    });
  });
  it('writes the Swift singleton and revision in one settings version on a legacy database', () => {
    const { db, repo } = openRepo();
    db.exec('CREATE TABLE app_settings (id INTEGER PRIMARY KEY CHECK (id = 1)); INSERT INTO app_settings VALUES (1)');
    expect(repo.get().appLanguage).toBe('system');

    expect(repo.update({ appLanguage: 'en', autoRefreshSeconds: 60 }, 3)).toEqual({ requestedVersion: 4, status: 'pending' });
    expect(repo.get()).toMatchObject({ version: 4, autoRefreshSeconds: 60, appLanguage: 'en' });
    expect(db.prepare("SELECT value_json, value_type, version FROM settings WHERE key = 'appSettings.revision'").get())
      .toEqual({ value_json: 'null', value_type: 'json', version: 4 });
    expect(() => repo.update({ appLanguage: 'zh-CN' }, 3)).toThrow(/stale settings version/);
    expect(repo.get().appLanguage).toBe('en');
    expect(() => repo.update({ appLanguage: 'fr' }, 4)).toThrow(/Invalid app language/);
    db.prepare("UPDATE app_settings SET app_language = 'zh-CN' WHERE id = 1").run();
    expect(repo.get().appLanguage).toBe('zh-CN');
  });
});
