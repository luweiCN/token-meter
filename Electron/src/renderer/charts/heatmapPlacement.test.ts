import { describe, expect, it } from 'vitest';
import { placeHeatmapPopover } from './heatmapPlacement.js';

describe('heatmap hover placement', () => {
  it('places the box above a cell near the right edge and aligns the arrow', () => {
    expect(placeHeatmapPopover({ left: 667, width: 8, top: 500, bottom: 508 }, 350, 240, 720, 800))
      .toEqual({ left: 358, top: 250, below: false, arrow: 313 });
  });
  it('flips below and stays inside the left margin when space above is limited', () => {
    expect(placeHeatmapPopover({ left: 18, width: 10, top: 72, bottom: 82 }, 350, 240, 720, 500))
      .toEqual({ left: 12, top: 92, below: true, arrow: 11 });
  });
});
