#!/usr/bin/env python3
import json
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
css_path = 'Electron/src/renderer/design-tokens.css'
css = re.sub(r'/\*.*?\*/', '', (root / css_path).read_text(), flags=re.S)
bands = json.loads((root / 'Sources/TokenMeterApp/Resources/token-heatmap-bands.json').read_text())
minimums = [band['minimumTokens'] for band in bands]
if len(minimums) != 7 or minimums[:2] != [0, 1] or minimums != sorted(set(minimums)):
    raise SystemExit('Invalid Token activity bands')

slots = {
    'canvas': '--bg', 'sidebar': '--sidebar-bg', 'surface': '--surface', 'raised': '--surface-2',
    'line': '--border', 'edge': '--border-strong', 'text': '--fg', 'secondary': '--fg-secondary',
    'muted': '--fg-muted', 'token': '--accent', 'primary': '--accent-solid', 'onPrimary': '--on-accent',
    'cost': '--cost', 'success': '--ok', 'warning': '--warn', 'danger': '--danger',
    'selection': '--tint-accent', 'costFill': '--tint-cost', 'successFill': '--tint-ok',
    'warningFill': '--tint-warn', 'dangerFill': '--tint-danger',
    'tokenBar': ('#1B3E4B', '#BAE6FD'), 'costBar': ('#4C3D7A', '#DDD6FE'),
    'anthropic': ('#D97757', '#C26646'), 'openAI': '--ok', 'google': '--accent',
}


def resolve(value, variables, visited=()):
    alias = re.fullmatch(r'var\((--[\w-]+)\)', value)
    if not alias:
        return value
    key = alias[1]
    if key in visited or key not in variables:
        raise SystemExit(f'Unresolved CSS variable {key}')
    return resolve(variables[key], variables, (*visited, key))


def swift_color(value, alpha_override=None):
    if re.fullmatch(r'#[0-9a-fA-F]{6}', value):
        return f'0x{value[1:].upper()}, 1'
    channels = re.fullmatch(r'rgba\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*([\d.]+)\s*\)', value)
    if not channels:
        raise SystemExit(f'Invalid color {value}')
    rgb = ''.join(f'{int(channel):02X}' for channel in channels.groups()[:3])
    return f'0x{rgb}, {alpha_override or channels[4]}'


themes = {}
for variant in ('dark', 'light'):
    match = re.search(r':root\[data-theme="' + variant + r'"\]\s*\{([^}]+)\}', css)
    if not match:
        raise SystemExit(f'Theme {variant} not found')
    variables = {key: value.strip() for key, value in re.findall(r'(--[\w-]+):\s*([^;]+);', match[1])}
    if variant == 'light':
        variables = {**themes['dark'], **variables}
    themes[variant] = variables

lines = [f'// Generated from {css_path} and token-heatmap-bands.json.', 'enum MeterPalette {',
         '    typealias Color = (rgb: UInt32, opacity: Double)']
for name, slot in slots.items():
    colors = []
    for index, (variant, variables) in enumerate(themes.items()):
        value = slot[index] if isinstance(slot, tuple) else resolve(variables[slot], variables)
        # Mobile uses slightly stronger fills for these dark badges.
        alpha = {'costFill': '0.11', 'dangerFill': '0.12'}.get(name) if variant == 'dark' else None
        colors.append(f'({swift_color(value, alpha)})')
    lines.append(f'    static let {name}: (dark: Color, light: Color) = ({", ".join(colors)})')

lines += ['', '    static let activityBands: [(minimumTokens: Int64, dark: UInt32, light: UInt32)] = [']
for band in bands:
    for theme in ('dark', 'light'):
        if not re.fullmatch(r'#[0-9a-fA-F]{6}', band[theme]):
            raise SystemExit(f'Invalid activity color {band[theme]}')
    lines.append(f"        ({band['minimumTokens']}, 0x{band['dark'][1:]}, 0x{band['light'][1:]}),")
lines += ['    ]', '}', '']

output = root / 'build/apple/MeterPalette.generated.swift'
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text('\n'.join(lines))
print(f'Generated {output.relative_to(root)} ({len(slots)} colors, {len(bands)} activity bands)')
