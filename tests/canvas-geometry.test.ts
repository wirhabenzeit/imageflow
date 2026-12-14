import assert from 'node:assert/strict';
import test from 'node:test';
import { mergeSheetMetadata, projectStageGeometry } from '../src/canvas-geometry';
import type { SheetMetadata } from '../src/desktop';

test('projectStageGeometry projects normalized sheet metadata onto live stage rectangles', () => {
  const sheets = [
    { spread: '.cover', x: 20, y: 10, width: 600, height: 300, widthMm: 450, heightMm: 225 },
    { spread: 'one', x: 32, y: 360, width: 800, height: 400, widthMm: 400, heightMm: 200 },
  ];
  const metadata = new Map<string, SheetMetadata>([
    ['one', {
      spread: 'one',
      widthMm: 400,
      heightMm: 200,
      boxes: [{ spread: 'one', id: 'hero', type: 'photo', upright: true, rect: { x: 20, y: 10, width: 100, height: 100 }, x: 0.1, y: 0.2, width: 0.5, height: 0.5 }],
      targets: [{ spread: 'one', edits: ['title'], occurrence: 0, upright: true, inlineText: true, x: 0.25, y: 0.1, width: 0.5, height: 0.1 }],
      setTargets: [{ spread: 'one', set: 'gallery', x: 0.5, y: 0.5, width: 0.4, height: 0.4 }],
    }],
  ]);
  const geo = projectStageGeometry(864, 800, sheets, metadata, 0);
  assert.ok(geo);
  assert.equal(geo.width, 864);
  assert.equal(geo.height, 800);
  assert.equal(geo.columns, undefined);
  assert.equal(geo.sheets.length, 2);
  // 400mm at 96dpi is 400 * 96 / 25.4 ≈ 1511.81px, so 800px wide has zoom ≈ 0.529166...
  assert.ok(Math.abs(geo.sheets[1].zoom! - 800 / (400 * 96 / 25.4)) < 1e-6);
  assert.equal(geo.boxes.length, 1);
  assert.deepEqual(
    { x: geo.boxes[0].x, y: geo.boxes[0].y, width: geo.boxes[0].width, height: geo.boxes[0].height },
    { x: 32 + 80, y: 360 + 80, width: 400, height: 200 },
  );
  assert.equal(geo.targets.length, 1);
  assert.deepEqual(
    { x: geo.targets[0].x, y: geo.targets[0].y, width: geo.targets[0].width, height: geo.targets[0].height },
    { x: 32 + 200, y: 360 + 40, width: 400, height: 40 },
  );
  assert.equal(geo.setTargets?.length, 1);
  assert.deepEqual(
    { x: geo.setTargets![0].x, y: geo.setTargets![0].y, width: geo.setTargets![0].width, height: geo.setTargets![0].height },
    { x: 32 + 400, y: 360 + 200, width: 320, height: 160 },
  );
});

test('projectStageGeometry preserves multi-column count and handles empty sheets', () => {
  assert.equal(projectStageGeometry(0, 0, [], new Map(), 2), undefined);
  const geo = projectStageGeometry(1000, 500, [{ spread: 'one', x: 10, y: 20, width: 400, height: 200, widthMm: 400, heightMm: 200 }], new Map(), 2);
  assert.equal(geo?.columns, 2);
  assert.equal(geo?.boxes.length, 0);
  assert.equal(geo?.targets.length, 0);
});

test('mergeSheetMetadata never lets stale screenshot positions override current book-status positions', () => {
  const sheet = (spread: string, boxId: string): SheetMetadata => ({
    spread,
    widthMm: 400,
    heightMm: 200,
    boxes: [{ spread, id: boxId, type: 'photo', upright: true, rect: { x: 0, y: 0, width: 100, height: 100 }, x: 0, y: 0, width: 0.5, height: 0.5 }],
    targets: [],
  });
  const oldScreenshot = new Map([['one', { revision: 'rev-1', meta: sheet('one', 'old-box') }]]);
  const currentStatus = { revision: 'rev-2', sheets: new Map([['one', sheet('one', 'new-box')]]) };
  const merged = mergeSheetMetadata('rev-2', currentStatus, oldScreenshot, new Map());
  assert.equal(merged.get('one')?.boxes[0].id, 'new-box', 'current book-status beats stale screenshot');

  const currentLive = new Map([['one', { revision: 'rev-2', meta: sheet('one', 'live-box') }]]);
  const withLive = mergeSheetMetadata('rev-2', currentStatus, oldScreenshot, currentLive);
  assert.equal(withLive.get('one')?.boxes[0].id, 'live-box', 'current live sheet beats current book-status');

  // While rev-2 book-status is still loading, prior metadata remains available as a fallback, but a current live sheet still wins.
  const pendingStatus = { revision: 'rev-1', sheets: new Map([['one', sheet('one', 'old-status')], ['two', sheet('two', 'two-old')]]) };
  const duringLoad = mergeSheetMetadata('rev-2', pendingStatus, oldScreenshot, currentLive);
  assert.equal(duringLoad.get('one')?.boxes[0].id, 'live-box');
  assert.equal(duringLoad.get('two')?.boxes[0].id, 'two-old');
});
