#!/usr/bin/env python3
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
css = (root / 'Electron/src/renderer/styles.css').read_text()
bands = json.loads((root / 'Sources/TokenMeterApp/Resources/token-heatmap-bands.json').read_text())
minimums = [band['minimumTokens'] for band in bands]
if minimums[:2] != [0, 1] or minimums != sorted(set(minimums)):
    raise SystemExit('Invalid desktop chart colors')
colors = {
    'background': 'bg', 'surface': 'surface', 'inset': 'surface2',
    'border': 'border', 'text': 'text', 'title': 'text-bright',
    'accent': 'accent-quiet', 'chart': 'accent', 'cost': 's13', 'axis': 'chart-axis'
}
lines = ['// Generated from Electron/src/renderer/styles.css.', 'struct CoolnightPalette {']
lines.extend(f'    let {name}: UInt32' for name in colors)
for variant in ('dark', 'light'):
    match = re.search(r':root\[data-theme="' + variant + r'"\]\s*\{([^}]+)\}', css)
    if not match:
        raise SystemExit(f'Theme {variant} not found')
    values = dict(re.findall(r'--([\w-]+):\s*#([0-9a-fA-F]{6})\s*;', match[1]))
    lines += ['', f'    static let {variant} = Self(']
    lines.extend(f'        {name}: 0x{values[css_name]},' for name, css_name in colors.items())
    lines[-1] = lines[-1].removesuffix(',')
    lines.append('    )')
lines += ['', '    static let activityBands: [(minimumTokens: Int64, dark: UInt32, light: UInt32)] = [']
for band in bands:
    dark = band['dark'].removeprefix('#')
    light = band['light'].removeprefix('#')
    lines.append(f"        ({band['minimumTokens']}, 0x{dark}, 0x{light}),")
lines.append('    ]')
lines += ['}', '']
(root / 'Apple/Shared/CoolnightPalette.generated.swift').write_text('\n'.join(lines))
