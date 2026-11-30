export interface TokenPrice {
  inputPerMTok?: number;
  outputPerMTok?: number;
  cacheReadPerMTok?: number;
  cacheWritePerMTok?: number;
}

export interface TokenMix {
  input: number;
  output: number;
  cacheRead: number;
  cacheWrite: number;
}

/// 没有记下输入、输出、缓存时，先用一组能改的日常比例，不把它说成实测。
export function mixFromTokens(input: number, output: number, cacheRead: number, cacheWrite: number): TokenMix {
  const parts = [input, output, cacheRead, cacheWrite].map((value) => value > 0 ? value : 0);
  const total = parts.reduce((sum, value) => sum + value, 0);
  if (total <= 0) return { input: 50, output: 30, cacheRead: 20, cacheWrite: 0 };
  const raw = parts.map((value) => value / total * 100);
  const floors = raw.map((value) => Math.floor(value));
  let left = 100 - floors.reduce((sum, value) => sum + value, 0);
  const order = raw
    .map((value, index) => ({ index, frac: value - Math.floor(value) }))
    .sort((a, b) => b.frac - a.frac || a.index - b.index);
  for (const item of order) {
    if (left <= 0) break;
    floors[item.index] += 1;
    left -= 1;
  }
  return { input: floors[0], output: floors[1], cacheRead: floors[2], cacheWrite: floors[3] };
}

/// budgetMicros 是这一窗的美元微元。modelPercent 是这个模型分到的百分比。
/// 返回 null 表示要用到的那一档没有牌价。
export function tokensForShare(budgetMicros: number, modelPercent: number, mix: TokenMix, price: TokenPrice): number | null {
  if (!(budgetMicros > 0) || !(modelPercent > 0)) return 0;
  const rows: Array<[number, number | undefined]> = [
    [mix.input, price.inputPerMTok],
    [mix.output, price.outputPerMTok],
    [mix.cacheRead, price.cacheReadPerMTok],
    [mix.cacheWrite, price.cacheWritePerMTok]
  ];
  let perMillion = 0;
  for (const [share, rate] of rows) {
    if (share <= 0) continue;
    if (rate === undefined || !Number.isFinite(rate) || rate < 0) return null;
    perMillion += share / 100 * rate;
  }
  if (!(perMillion > 0)) return null;
  const usd = budgetMicros / 1_000_000 * (modelPercent / 100);
  return Math.round(usd / perMillion * 1_000_000);
}
