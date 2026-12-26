import assert from 'node:assert/strict';
import test from 'node:test';
import { coverGuides, spreadGuides } from '../src/canvas-guides';
import type { ResolvedCover } from '../src/cover';
import type { ResolvedFormat } from '../src/format';

const format = (facingPages: boolean) => ({ facingPages, spreadWidth: facingPages ? 406 : 206, height: 106, pageWidth: facingPages ? 203 : 206,
  trim: { width: 200, height: 100 }, bleed: { top: 3, bottom: 3, left: 3, right: 3, outside: 3, binding: 0 },
  safe: { top: 5, bottom: 5, left: 6, right: 6, outside: 8, binding: 12 } }) as unknown as ResolvedFormat;
const rounded = (guides: ReturnType<typeof spreadGuides>) => guides.map(({ kind, x, y, width, height }) => [kind, ...[x, y, width, height].map((value) => Math.round(value * 10000) / 10000)]);

test('a spread has its trim, its fold and a safe area per page, narrower towards the binding', () => {
  assert.deepEqual(rounded(spreadGuides(format(true))), [
    ['trim', 0.0074, 0.0283, 0.9852, 0.9434], ['fold', 0.5, 0, 0, 1],
    ['safe', 0.0271, 0.0755, 0.4433, 0.8491], ['safe', 0.5296, 0.0755, 0.4433, 0.8491],
  ]);
  assert.deepEqual(spreadGuides(format(false)).map(({ kind }) => kind), ['trim', 'safe']);
});

test('the cover has its trim, the safe areas it has, its folds and where to keep off them', () => {
  const area = (x: number, width: number) => ({ x, y: 0, width, height: 100 });
  const geometry = { sheet: { x: -10, y: -10, width: 220, height: 120 }, trim: area(0, 200), safe: { back: area(10, 80), spine: null, front: area(110, 80) },
    folds: [90, 110], avoid: [area(85, 10)] } as unknown as ResolvedCover;
  const guides = coverGuides(geometry);
  assert.deepEqual(guides.map(({ kind }) => kind), ['trim', 'safe', 'safe', 'fold', 'fold', 'avoid']);
  assert.deepEqual(rounded([guides[3]]), [['fold', 0.4545, 0, 0, 1]]);
});
