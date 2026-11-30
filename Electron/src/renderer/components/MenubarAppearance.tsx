import type {
  MenubarAppearance as MenubarAppearanceModel,
  MenubarStyleId,
  PeakBadgeStyle,
  SettingsPatch,
  SettingsSnapshot
} from '../api.js';
import { useSettings } from '../stores/settingsStore.js';
import { useSettingsSave } from '../stores/useSettingsSave.js';
import { MenubarPreviewBar, PREVIEW_PROVIDERS, type MenubarPreviewState } from './MenubarPreview.js';
import { ProviderBrandMark } from './ProviderBrandMark.js';
import { selectedMenuWindows } from './ProviderMenuSettings.js';
import { QUOTA_PROVIDERS, quotaProviderLabel, quotaWindowLabel } from '../providers.js';

/// 菜单栏外观、全局显示规则与各供应商的菜单栏窗口选择。
/// 元素锁定与切换副作用 = spec §3 表（Swift MenuBarQuotaModel.effectiveElements 同表，
/// 两端注释互指）。所有改动即时保存，Swift 端经 settingsChanged 即时重投影。

const STYLE_GROUPS: Array<{ title: string; items: Array<{ id: MenubarStyleId; name: string }> }> = [
  {
    title: '基础',
    items: [
      { id: 'rings', name: '同心双环' },
      { id: 'vbars', name: '双竖条' },
      { id: 'hbar', name: '迷你横条' },
      { id: 'digits', name: '纯数字' },
      { id: 'dots', name: '状态点' },
      { id: 'caps', name: '胶囊电池' },
      { id: 'ticks', name: '分段刻度' },
      { id: 'ring1', name: '单环' }
    ]
  },
  {
    title: '紧凑图形',
    items: [
      { id: 'grid', name: '点阵网格' },
      { id: 'sentinel', name: '哨兵' },
      { id: 'monogram', name: '字母色徽' },
      { id: 'strip', name: '堆叠条' }
    ]
  },
  {
    title: '紧凑数字',
    items: [
      { id: 'tagnum', name: '字标数字' },
      { id: 'deck2', name: '双层堆叠' }
    ]
  },
  {
    title: '图形与数字',
    items: [
      { id: 'ringdeck', name: '环+堆叠' },
      { id: 'barsdeck', name: '竖条+堆叠' }
    ]
  }
];

const STYLE_NAMES: Record<string, string> = Object.fromEntries(
  STYLE_GROUPS.flatMap((group) => group.items.map((item) => [item.id, item.name]))
);

export function currentStyleName(snapshot: SettingsSnapshot): string {
  return STYLE_NAMES[snapshot.menubarAppearance.style] ?? snapshot.menubarAppearance.style;
}

const PREVIEW_PROVIDER_IDS: Record<string, string> = {
  claude: 'claude-code',
  codex: 'codex',
  antigravity: 'antigravity',
  zhipu: 'zhipu',
  opencodeGo: 'opencode-go',
  commandCode: 'command-code',
  grok: 'grok'
};

/// settings → 预览状态：真实 override 映射到 demo 家；OMP 无真实映射，恒显示（演示密度）。
export function previewStateFromSettings(snapshot: SettingsSnapshot): MenubarPreviewState {
  const pinned = Object.entries(PREVIEW_PROVIDER_IDS).find(([, id]) => id === snapshot.menubarAppearance.pinnedBalanceProviderId);
  const pinnedOverride = pinned && snapshot.providerOverrides.find((provider) => provider.providerId === pinned[1]);
  return {
    style: snapshot.menubarAppearance.style,
    showName: snapshot.menubarAppearance.showName,
    showGlyph: snapshot.menubarAppearance.showGlyph,
    showNumber: snapshot.menubarAppearance.showNumber,
    usage: snapshot.menubarAppearance.usage,
    windowOrder: snapshot.menubarAppearance.windowOrder,
    showPeakBadge: snapshot.menubarAppearance.showPeakBadge,
    peakBadgeStyle: snapshot.menubarAppearance.peakBadgeStyle,
    pinnedBalance: pinned && pinnedOverride?.enabled !== false
      ? { demoId: pinned[0], name: quotaProviderLabel(pinned[1], pinnedOverride?.displayName) } : undefined,
    providers: PREVIEW_PROVIDERS.map((demo) => {
      const realId = PREVIEW_PROVIDER_IDS[demo.id];
      const override = realId === undefined
        ? undefined
        : snapshot.providerOverrides.find((o) => o.providerId === realId);
      return {
        id: demo.id,
        visible: override?.showInMenuBar ?? true,
        glyphWindow: override?.menubarGlyphWindow ?? 'all',
        numberWindow: override?.menubarNumberWindow ?? 'all',
        glyphWindows: override?.menubarGlyphWindows,
        numberWindows: override?.menubarNumberWindows
      };
    })
  };
}

/// 样式切换副作用（稿 JS 画廊 click 规则；Swift 端由 effectiveElements 归一化兜底）。
export function stylePatch(style: MenubarStyleId, current: { showName: boolean; showNumber: boolean }): SettingsPatch {
  const patch: SettingsPatch = { menubarStyle: style };
  if (style === 'digits') {
    patch.menubarShowGlyph = false;
  } else if (style === 'monogram') {
    patch.menubarShowName = true;
    patch.menubarShowGlyph = false;
  } else if (style === 'tagnum' || style === 'deck2') {
    patch.menubarShowNumber = true;
    patch.menubarShowGlyph = false;
  } else if (style === 'ringdeck' || style === 'barsdeck') {
    patch.menubarShowNumber = true;
    patch.menubarShowGlyph = true;
  } else if (style === 'grid' || style === 'strip' || style === 'sentinel') {
    patch.menubarShowGlyph = true;
  } else if (!current.showName && !current.showNumber) {
    patch.menubarShowGlyph = true;
  }
  return patch;
}

/// 元素锁定表（spec §3）：锁定的开关禁用、显示值由样式钉死。
export function elementLocks(style: MenubarStyleId): { name?: boolean; glyph?: boolean; pct?: boolean } {
  if (style === 'digits') return { glyph: true };
  if (style === 'monogram') return { name: true, glyph: true };
  if (style === 'tagnum' || style === 'deck2') return { glyph: true, pct: true };
  if (style === 'ringdeck' || style === 'barsdeck') return { glyph: true, pct: true };
  if (style === 'grid' || style === 'strip' || style === 'sentinel') return { glyph: true };
  return {};
}

/// 图形列、数字列何时不能选窗口。混合系和数字支的本体不受「元素」开关关掉。
export function menuWindowDisabled(appearance: MenubarAppearanceModel): { glyph: boolean; number: boolean } {
  const effective = effectiveElements(appearance);
  const noGlyphStyle = ['digits', 'monogram', 'tagnum', 'deck2'].includes(appearance.style);
  const hybrid = appearance.style === 'ringdeck' || appearance.style === 'barsdeck';
  const digitBranch = appearance.style === 'tagnum' || appearance.style === 'deck2';
  return {
    glyph: noGlyphStyle || (!effective.glyph && !hybrid),
    number: !effective.pct && !digitBranch && !hybrid
  };
}

/// 元素开关的有效显示值（Swift MenuBarQuotaModel.effectiveElements 同表）。
function effectiveElements(appearance: MenubarAppearanceModel): { name: boolean; glyph: boolean; pct: boolean } {
  let name = appearance.showName;
  let glyph = appearance.showGlyph;
  let pct = appearance.showNumber;
  switch (appearance.style) {
    case 'digits':
      glyph = false;
      break;
    case 'monogram':
      name = true;
      glyph = false;
      break;
    case 'tagnum':
    case 'deck2':
      glyph = false;
      pct = true;
      break;
    case 'ringdeck':
    case 'barsdeck':
      glyph = true;
      pct = true;
      break;
    case 'grid':
    case 'strip':
    case 'sentinel':
      glyph = true;
      break;
    default:
      break;
  }
  if (!name && !glyph && !pct) {
    if (appearance.style === 'digits') pct = true;
    else glyph = true;
  }
  return { name, glyph, pct };
}

/// 画廊缩略：单家中性色示意（CSS .mbg-thumb 把填充统一成 currentColor）。
function StyleThumb({ style }: { style: MenubarStyleId }) {
  const arc = (r: number, pct: number, cx: number, cy: number, width: number) => {
    const length = 2 * Math.PI * r;
    return (
      <>
        <circle cx={cx} cy={cy} r={r} fill="none" stroke="color-mix(in srgb, currentColor 25%, transparent)" strokeWidth={width} />
        <circle
          cx={cx}
          cy={cy}
          r={r}
          fill="none"
          stroke="currentColor"
          strokeWidth={width}
          strokeDasharray={`${(length * pct) / 100} ${length}`}
          transform={`rotate(-90 ${cx} ${cy})`}
        />
      </>
    );
  };
  switch (style) {
    case 'rings':
    case 'ringdeck':
      return (
        <span style={{ display: 'inline-flex', alignItems: 'center', gap: 3 }}>
          <svg width={17} height={17} viewBox="0 0 17 17">
            {arc(7, 62, 8.5, 8.5, 1.8)}
            {arc(4, 41, 8.5, 8.5, 1.8)}
          </svg>
          {style === 'ringdeck' ? (
            <span className="mb-deck2">
              <span className="u"><b>CC</b><span className="pct">62</span></span>
            </span>
          ) : null}
        </span>
      );
    case 'ring1':
      return (
        <svg width={15} height={15} viewBox="0 0 15 15">{arc(6, 62, 7.5, 7.5, 2)}</svg>
      );
    case 'vbars':
    case 'barsdeck':
      return (
        <span style={{ display: 'inline-flex', alignItems: 'center', gap: 3 }}>
          <span className="mb-vbars">
            <span className="tr"><i style={{ height: '62%' }} /></span>
            <span className="tr"><i style={{ height: '41%' }} /></span>
          </span>
          {style === 'barsdeck' ? (
            <span className="mb-deck2">
              <span className="u"><b>CC</b><span className="pct">62</span></span>
            </span>
          ) : null}
        </span>
      );
    case 'hbar':
      return (
        <span className="mb-hbar">
          <span className="tr"><i style={{ width: '62%' }} /></span>
          <span className="tr"><i style={{ width: '41%' }} /></span>
        </span>
      );
    case 'digits':
      return <span className="pct">62<i style={{ fontStyle: 'normal', opacity: 0.45 }}>·</i>41</span>;
    case 'dots':
      return (
        <span className="mb-dots"><i /><i /></span>
      );
    case 'caps':
      return (
        <span className="mb-caps">
          <span className="c"><i style={{ width: '62%' }} /></span>
          <span className="c"><i style={{ width: '41%' }} /></span>
        </span>
      );
    case 'ticks':
      return (
        <span className="mb-ticks"><i className="f" /><i className="f" /><i className="f" /><i /><i /></span>
      );
    case 'grid':
      return (
        <span className="mb-grid4" style={{ gridTemplateColumns: 'repeat(2, 5.5px)' }}><i /><i /><i /><i /></span>
      );
    case 'strip':
      return (
        <span className="mb-strip"><i /><i /><i /><i /></span>
      );
    case 'monogram':
      return (
        <span className="mb-monogram"><b>C</b><b>X</b><b>智</b></span>
      );
    case 'sentinel':
      return (
        <span className="mb-logo">
          <svg width={13} height={13} viewBox="0 0 22 22" fill="none">
            <rect x={1} y={1} width={20} height={20} rx={5} stroke="currentColor" strokeWidth={2} />
            <path d="M6 13.5 9 8.5l2.6 3.6L14 6.5l2 7" stroke="currentColor" strokeWidth={2} strokeLinecap="round" strokeLinejoin="round" />
          </svg>
        </span>
      );
    case 'tagnum':
      return (
        <span className="mb-tagnum">
          <span className="u"><b>C</b><span className="pct">62</span></span>
          <span className="u"><b>X</b><span className="pct">34</span></span>
        </span>
      );
    case 'deck2':
      return (
        <span className="mb-deck2">
          <span className="u"><b>CC</b><span className="pct">62</span></span>
          <span className="u"><b>CX</b><span className="pct">34</span></span>
        </span>
      );
    default:
      return null;
  }
}

export function MenubarAppearance() {
  const settings = useSettings();
  const appearance = settings.menubarAppearance;
  const { save, saving, saveError } = useSettingsSave();
  const apply = (patch: Parameters<typeof save>[0]) => { void save(patch); };

  const locks = elementLocks(appearance.style);
  const effective = effectiveElements(appearance);
  const onCount = Number(effective.name) + Number(effective.glyph) + Number(effective.pct);

  const elementRow = (key: 'name' | 'glyph' | 'pct', label: string, patchKey: keyof SettingsPatch) => (
    <div className="detail-row">
      <span>{label}</span>
      <button type="button" className={effective[key] ? 'sw on' : 'sw'} aria-label={label} aria-pressed={effective[key]}
        disabled={locks[key] || (effective[key] && onCount === 1)}
        onClick={() => apply((current) => ({ [patchKey]: !effectiveElements(current.menubarAppearance)[key] } as SettingsPatch))} />
    </div>
  );

  const preview = previewStateFromSettings(settings);

  return (
    <fieldset className="detail-fields menubar-settings" disabled={saving}>
      <section className="detail-section menubar-preview-section" aria-label="菜单栏预览">
        <div className="mbprev">
          <MenubarPreviewBar mode="dark" state={preview} />
          <MenubarPreviewBar mode="light" state={preview} />
        </div>
      </section>
      {saveError ? <p className="status-error" role="status">设置保存失败：{saveError}</p> : null}
      <details className="detail-disclosure menubar-style">
        <summary>样式 <span className="entry-meta">{currentStyleName(settings)}</span></summary>
        <div className="mbgal">
          {STYLE_GROUPS.map((group) => (
            <StyleGroup key={group.title} group={group} activeStyle={appearance.style}
              onPick={(style) => apply((current) => stylePatch(style, { showName: current.menubarAppearance.showName, showNumber: current.menubarAppearance.showNumber }))} />
          ))}
        </div>
      </details>

      <section className="detail-section" aria-label="菜单栏内容">
        <h3>显示内容</h3>
        {elementRow('name', '品牌短名', 'menubarShowName')}
        {elementRow('glyph', '图形', 'menubarShowGlyph')}
        {elementRow('pct', '剩余百分比数字', 'menubarShowNumber')}
        {onCount === 1 ? <p className="detail-note">至少保留一个元素</p> : null}
        <div className="detail-row">
          <span>窗口顺序</span>
          <div className="seg" role="group" aria-label="双窗口顺序">
            {([['longFirst', '7d'], ['shortFirst', '5h']] as const).map(([value, label]) => (
              <button key={value} type="button" className={appearance.windowOrder === value ? 'on' : ''}
                aria-pressed={appearance.windowOrder === value} onClick={() => apply({ menubarWindowOrder: value })}>
                {quotaWindowLabel(label)}在前
              </button>
            ))}
          </div>
        </div>
        <div className="detail-row">
          <span>今日用量</span>
          <div className="seg" role="group" aria-label="今日用量">
            {([['off', '关闭'], ['tok', 'Token'], ['cost', '花费']] as const).map(([value, label]) => (
              <button key={value} type="button" className={appearance.usage === value ? 'on' : ''}
                aria-pressed={appearance.usage === value} onClick={() => apply({ menubarUsage: value })}>
                {label}
              </button>
            ))}
          </div>
        </div>
      </section>

      <section className="detail-section" aria-label="各供应商菜单栏窗口">
        <h3>各供应商显示与窗口</h3>
        <p className="detail-note">控制每家供应商在顶部菜单栏的显示开关及图形、数字窗口，修改后上方预览实时更新。</p>
        <div className="mb-providers">
          {QUOTA_PROVIDERS.filter((provider) => provider.menuWindows).map((provider) => {
            const override = settings.providerOverrides.find((item) => item.providerId === provider.id);
            const displayName = quotaProviderLabel(provider.id, override?.displayName);
            const providerEnabled = override?.enabled ?? provider.id !== 'antigravity';
            const visible = override?.showInMenuBar ?? true;
            const disabled = menuWindowDisabled(appearance);
            const all = provider.menuWindows!;
            const glyph = selectedMenuWindows(all, override?.menubarGlyphWindows, override?.menubarGlyphWindow);
            const number = selectedMenuWindows(all, override?.menubarNumberWindows, override?.menubarNumberWindow);
            return (
              <div className="mb-provider-row" key={provider.id}>
                <div className="mb-provider-head">
                  <span className="mb-provider-id">
                    <span className="mb-provider-mark"><ProviderBrandMark providerId={provider.id} /></span>
                    <span className="mb-provider-name">{displayName}</span>
                    {!providerEnabled ? <span className="qp-badge">已停用</span> : null}
                  </span>
                  <button
                    type="button"
                    className={visible ? 'sw on' : 'sw'}
                    aria-pressed={visible}
                    aria-label={`${provider.name} 菜单栏显示`}
                    onClick={() => apply((current) => {
                      const item = current.providerOverrides.find((candidate) => candidate.providerId === provider.id);
                      return { providerMenubarVisible: { [provider.id]: !(item?.showInMenuBar ?? true) } };
                    })}
                  />
                </div>
                {visible && all.length > 1 ? (
                  <div className="mb-provider-windows">
                    <MenubarWindowPicker
                      label="图形"
                      groupLabel={`${provider.name} 图形窗口`}
                      windows={all}
                      selected={glyph}
                      disabled={disabled.glyph}
                      onChange={(labels) => apply({ providerGlyphWindows: { [provider.id]: labels } })}
                    />
                    <MenubarWindowPicker
                      label="数字"
                      groupLabel={`${provider.name} 数字窗口`}
                      windows={all}
                      selected={number}
                      disabled={disabled.number}
                      onChange={(labels) => apply({ providerNumberWindows: { [provider.id]: labels } })}
                    />
                  </div>
                ) : null}
              </div>
            );
          })}
        </div>
      </section>

      <section className="detail-section" aria-label="峰谷时段">
        <h3>计费时段</h3>
        <div className="detail-row">
          <span>在顶部菜单栏显示峰/谷标识</span>
          <button type="button" className={appearance.showPeakBadge ? 'sw on' : 'sw'} aria-label="在顶部菜单栏显示峰/谷标识"
            aria-pressed={appearance.showPeakBadge} onClick={() => apply((current) => ({ menubarShowPeakBadge: !current.menubarAppearance.showPeakBadge }))} />
        </div>
        {appearance.showPeakBadge ? (
          <div className="detail-row">
            <span>标识样式</span>
            <div className="seg" role="group" aria-label="峰谷标识样式">
              {([
                ['dotWord', '点 + 字'],
                ['dot', '仅圆点'],
                ['word', '仅文字'],
                ['pill', '胶囊']
              ] as Array<[PeakBadgeStyle, string]>).map(([value, label]) => (
                <button key={value} type="button" className={appearance.peakBadgeStyle === value ? 'on' : ''}
                  aria-pressed={appearance.peakBadgeStyle === value} onClick={() => apply({ menubarPeakBadgeStyle: value })}>
                  {label}
                </button>
              ))}
            </div>
          </div>
        ) : null}
        <div className="detail-row">
          <span>在菜单栏弹窗中显示峰谷时段</span>
          <button type="button" className={appearance.showPeakSection ? 'sw on' : 'sw'} aria-label="在菜单栏弹窗中显示峰谷时段"
            aria-pressed={appearance.showPeakSection} onClick={() => apply((current) => ({ menubarShowPeakSection: !current.menubarAppearance.showPeakSection }))} />
        </div>
      </section>
    </fieldset>
  );
}

function StyleGroup({
  group,
  activeStyle,
  onPick
}: {
  group: { title: string; items: Array<{ id: MenubarStyleId; name: string }> };
  activeStyle: MenubarStyleId;
  onPick: (style: MenubarStyleId) => void;
}) {
  return (
    <>
      <div className="mbgal-h">{group.title}</div>
      {group.items.map((item) => (
        <button
          key={item.id}
          type="button"
          className={activeStyle === item.id ? 'mbg on' : 'mbg'}
          aria-pressed={activeStyle === item.id}
          onClick={() => onPick(item.id)}
        >
          <span className="mbg-thumb"><StyleThumb style={item.id} /></span>
          <span className="mbg-name">{item.name}</span>
        </button>
      ))}
    </>
  );
}

function MenubarWindowPicker({
  label,
  groupLabel,
  windows,
  selected,
  disabled,
  onChange
}: {
  label: string;
  groupLabel: string;
  windows: readonly string[];
  selected: readonly string[];
  disabled: boolean;
  onChange: (value: string[]) => void;
}) {
  return (
    <div className="mb-window-picker">
      <span className="mb-window-label">{label}</span>
      {disabled ? (
        <span className="entry-meta">当前样式未显示</span>
      ) : (
        <div className="seg" role="group" aria-label={groupLabel}>
          {windows.map((item) => {
            const on = selected.includes(item);
            return (
              <button
                key={item}
                type="button"
                className={on ? 'on' : ''}
                aria-pressed={on}
                disabled={on && selected.length === 1}
                onClick={() => onChange(on ? selected.filter((existing) => existing !== item) : [...selected, item])}
              >
                {quotaWindowLabel(item)}
              </button>
            );
          })}
        </div>
      )}
    </div>
  );
}
