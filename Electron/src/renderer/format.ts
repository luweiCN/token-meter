/// <reference lib="es2023.intl" />

/// 概览页各处共用的格式化。放一处，避免 KPI、排行、会话列表各写一份漂移。

/// 金额显示口径：美元照存储值直出，人民币按主进程注入的日更汇率换算。
/// settingsStore.load() 每次拿到设置后同步进来；未加载前默认美元，
/// 避免初始化一闪而过的人民币估值。
let moneyDisplay: { currency: 'usd' | 'cny'; usdToCny: number } = { currency: 'usd', usdToCny: 6.76 };

export function setMoneyDisplay(currency: 'usd' | 'cny', usdToCny: number): void {
  moneyDisplay = { currency, usdToCny };
}

export function formatCount(value: number): string {
  return new Intl.NumberFormat('en-US').format(value);
}

/// dailyScale：单日范围的数字永远不升到 B——十亿级写成「2398.5M」，每涨一百万
/// 都看得见（1 位小数的 B 会把百万级变化吞掉）。多天聚合（周/月/总计）才用 B。
export function formatTokens(value: number, singleDay = false): string {
  const magnitude = Math.abs(value);
  if (magnitude < 1_000) return formatCount(Math.round(value));
  if (!singleDay && magnitude >= 1_000_000_000_000) return compactUnit(value, 1_000_000_000_000, 'T');
  if (!singleDay && magnitude >= 1_000_000_000) return compactUnit(value, 1_000_000_000, 'B');
  if (magnitude >= 1_000_000) return compactUnit(value, 1_000_000, 'M');
  return compactUnit(value, 1_000, 'K');
}

function compactUnit(value: number, unit: number, label: string): string {
  const precision = Math.abs(value) >= unit * 1000 ? 1 : 2;
  const maximum = (10 ** precision * 1000 - 1) / 10 ** precision;
  const scaled = Math.abs(value / unit);
  const displayed = scaled < 1000 ? Math.min(scaled, maximum) : scaled;
  return (value < 0 ? '−' : '') + Number(displayed.toFixed(precision)) + label;
}

/// Token 为 0 且有未上报事件时显示破折号，避免把“没有字段”伪装成真实零值。
export function formatReportedTokens(value: number, unreportedEvents: number, dailyScale = false): string {
  if (value === 0 && unreportedEvents > 0) return '—';
  return formatTokens(value, dailyScale);
}

const creditNumberFormat = new Intl.NumberFormat('en-US', { maximumFractionDigits: 2 });

const creditBalanceFormat = new Intl.NumberFormat('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });

export function formatCreditAmount(amount: number | string, fixed = false): string {
  const value = typeof amount === 'string' ? amount.replaceAll(',', '') : amount;
  const numeric = Number(value);
  if (!Number.isFinite(numeric)) return String(amount);
  if (numeric !== 0 && Math.abs(numeric) < 0.01) return numeric < 0 ? '>-0.01' : '<0.01';
  // Intl formats the decimal text directly, including values beyond Number.MAX_SAFE_INTEGER.
  return (fixed ? creditBalanceFormat : creditNumberFormat).format(value as number | `${number}`);
}

/// Credits 以 10^-12 的整数存储。主进程以文本传 Int64，避免超过
/// Number.MAX_SAFE_INTEGER 后静默丢精度。只允许在调用方已按 provider 分组后格式化。
export function formatCredits(picos: string | number): string {
  const raw = creditPicosBigInt(picos);
  const scale = 1_000_000_000_000n;
  const absolute = raw < 0n ? -raw : raw;
  const whole = absolute / scale;
  const fraction = (absolute % scale).toString().padStart(12, '0');
  const sign = raw < 0n ? '-' : '';
  return `${formatCreditAmount(`${sign}${whole}.${fraction}`)} Credits`;
}

export function addCreditPicos(lhs: string | number, rhs: string | number): string {
  return (creditPicosBigInt(lhs) + creditPicosBigInt(rhs)).toString();
}

function creditPicosBigInt(value: string | number): bigint {
  if (typeof value === 'string') return BigInt(value);
  if (!Number.isFinite(value) || !Number.isInteger(value)) throw new Error('Credits picos 必须是整数');
  return BigInt(value);
}

/// 成本以微美元存储。成本从 rollup 读出来永远是数字（NULL 已被折成 0），看不出是否完整——
/// 「部分未知」由 costUnknownEvents 单独表达，见 formatUnknownCostNote 与各处调用点。
export function formatUsdMicros(micros: number, options?: { approximate?: boolean }): string {
  return formatMoney(micros, moneyDisplay.currency, options?.approximate);
}

export function formatUsdReference(micros: number, approximate = false): string | null {
  return moneyDisplay.currency === 'cny' ? formatMoney(micros, 'usd', approximate) : null;
}

function formatMoney(micros: number, currency: 'usd' | 'cny', approximate = false): string {
  const cny = currency === 'cny';
  const amount = micros / 1_000_000 * (cny ? moneyDisplay.usdToCny : 1);
  const digits = approximate && Math.abs(amount) >= 10 ? 0 : 2;
  return formatMoneyValue(amount, cny ? 'CNY' : 'USD', 'en', digits, digits);
}

export function formatMoneyValue(value: number, currency: 'USD' | 'CNY', locale: string, min = 2, max = 2): string {
  const digits = new Intl.NumberFormat(locale, { minimumFractionDigits: min, maximumFractionDigits: max });
  const symbol = currency === 'CNY' ? '¥' : '$';
  return (value < 0 ? '-' : '') + symbol + digits.format(Math.abs(value));
}

/// 每一处展示成本的地方都要能表达「其中若干条事件价格未知」（前置事实）。
export function formatUnknownCostNote(unknownEvents: number): string | null {
  if (unknownEvents <= 0) return null;
  return `${formatCount(unknownEvents)} 条事件价格未知`;
}

export function formatDuration(ms: number): string {
  if (ms < 0) ms = 0;
  const minutes = Math.floor(ms / 60_000);
  if (minutes < 1) return '不到 1 分钟';
  if (minutes < 60) return `${minutes} 分钟`;
  const hours = Math.floor(minutes / 60);
  const rem = minutes % 60;
  return rem === 0 ? `${hours} 小时` : `${hours} 小时 ${rem} 分`;
}

export function formatRelative(msSince: number): string {
  if (msSince < 0) msSince = 0;
  const seconds = Math.floor(msSince / 1000);
  if (seconds < 60) return `${seconds} 秒前`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} 分钟前`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} 小时前`;
  const days = Math.floor(hours / 24);
  return `${days} 天前`;
}

/// 卡片里的紧凑时长（设计稿风格）：32m / 2h 21m / 3d 2h。
/// 完整中文版（formatDuration）在弹窗等宽裕处继续用。
export function formatDurationShort(ms: number): string {
  const minutes = Math.floor(ms / 60_000);
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ${minutes % 60}m`;
  const days = Math.floor(hours / 24);
  return `${days}d ${hours % 24}h`;
}

/// 目录/文件大小的人类可读形式（设置页 E 区与索引状态页共用）。
export function formatBytes(bytes: number): string {
  if (bytes >= 1024 ** 3) return `${(bytes / 1024 ** 3).toFixed(1)} GB`;
  if (bytes >= 1024 ** 2) return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
  return `${Math.max(1, Math.round(bytes / 1024))} KB`;
}

/// SQLite 的 datetime('now') 存 UTC 但无时区后缀，直接 Date.parse 会按本地时区
/// 解析——UTC+8 下「最近扫描」凭空多出 8 小时（用户实测）。补上 Z 再解析。
export function parseUtcTimestamp(value: string): number {
  const normalized = value.includes('T') ? value : `${value.replace(' ', 'T')}Z`;
  return Date.parse(normalized);
}
