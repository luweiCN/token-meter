import assets from '../../../../Sources/TokenMeterApp/Resources/agent-brand-assets.json';
import commandCode from '../assets/providers/command-code.svg';
import qoder from '../assets/providers/qoder.svg';
import zai from '../assets/providers/zai.svg';

interface BrandAsset {
  viewBox?: number[];
  paths?: Array<{ d: string; fillLight: number; fillDark: number; evenOdd: boolean }>;
  pngBase64?: string;
}

const sharedMarks: Readonly<Record<string, BrandAsset | undefined>> = assets;
const standaloneMarks = new Map([
  ['zhipu', zai],
  ['command-code', commandCode],
  ['qoder', qoder]
]);

const brandIds = new Map([
  ['antigravity', 'antigravity-cli'],
  ['opencode-go', 'opencode'],
  ['qoder-cli', 'qoder'],
  ['qoder-desktop', 'qoder']
]);

function hexColor(value: number): string {
  return '#' + value.toString(16).padStart(6, '0');
}

export function ProviderBrandMark({ providerId }: { providerId: string }) {
  const brandId = brandIds.get(providerId) ?? providerId;
  const mark = sharedMarks[brandId];
  const source = standaloneMarks.get(brandId) ?? (mark?.pngBase64 ? `data:image/png;base64,${mark.pngBase64}` : undefined);
  if (source) {
    return <img className="quota-provider-mark" width="24" height="24" src={source} alt="" />;
  }
  if (!mark?.viewBox || !mark.paths) return null;

  return (
    <svg className="quota-provider-mark" width="24" height="24" viewBox={mark.viewBox.join(' ')} aria-hidden="true">
      {mark.paths.map(({ d, fillLight, fillDark, evenOdd }) => (
        <path key={d} d={d} fillRule={evenOdd ? 'evenodd' : 'nonzero'}
          style={{ fill: `light-dark(${hexColor(fillLight)}, ${hexColor(fillDark)})` }} />
      ))}
    </svg>
  );
}
