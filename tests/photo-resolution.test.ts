import assert from 'node:assert/strict';
import { test } from 'node:test';
import { countResolution, newResolution, renderedPrint } from '../src/photo-resolution';

test('the photos of a render are counted with the one that prints at the fewest pixels', () => {
  const found = newResolution(180);
  countResolution(found, 300.4, { spread: 'a', box: 'hero', source: 'p1' });
  countResolution(found, 190.6, { spread: 'b', page: 'left', box: 'hero', source: 'p2' });
  countResolution(found, undefined, { spread: 'c', box: 'hero', source: 'p3' });
  countResolution(found, NaN, { spread: 'c', box: 'side', source: 'p4' });
  assert.deepEqual(found, { minimumPpi: 180, measured: 2, notMeasured: 2, lowest: { ppi: 191, spread: 'b', page: 'left', box: 'hero', source: 'p2' } });
  assert.deepEqual(newResolution(undefined), { minimumPpi: null, measured: 0, notMeasured: 0 });
});

test('a drawn photo box gives its pixels and measured ppi, else what an estimate needs (API-021)', () => {
  const placement = { centerX: 0.5, centerY: 0.5, zoom: 1 };
  const box = { width: 254, height: 127 };
  assert.deepEqual(renderedPrint('301.6', { width: 6000, height: 4000 }, placement, box), { widthPx: 6000, heightPx: 4000, ppi: 302, measured: true });
  assert.deepEqual(renderedPrint(undefined, undefined, placement, box), { ppi: null, measured: false, placement, boxMm: box });
});
