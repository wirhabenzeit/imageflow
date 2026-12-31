import assert from 'node:assert/strict';
import { test } from 'node:test';
import { spreadCommandState, insertionAfter } from '../src/spread-commands';
import { layoutFootprint } from '../src/layouts';
import { mm, pageSequence, printFormat } from '../src/format';
import type { FacingFormat } from '../src/format';
import { spreadSelectionOrder } from '../src/spread-order';
import { chooseFormat, templateInfo, templateSchema } from '../src/template';
import { projectSchema } from '../src/project';

const template = templateInfo(chooseFormat(templateSchema.parse({
  id: 'ordering', version: '1', contract: 1,
  format: printFormat({ label: 'Test', trim: { width: mm(100), height: mm(100) }, bleed: mm(3), safe: mm(5),
    pageCount: { min: 20, max: 100, step: 2 } }),
  spreads: {
    opening: { label: 'Opening', span: 'page', sides: ['right'], render: () => null },
    body: { label: 'Body', render: () => null },
    closing: { label: 'Closing', span: 'page', sides: ['left'], render: () => null },
  },
})));
const facing = template.format as FacingFormat;
const spreads = projectSchema.parse({ schemaVersion: 1, title: 'Order', template: { id: 'ordering', version: '1' },
  spreads: ['opening', 'body', 'body', 'body', 'closing'].map((definition, i) => ({ id: 's' + i, definition })),
}).spreads;

test('selection moves preserve relative order and cannot displace valid single ends', () => {
  const order = (ids: string[], direction: 'up' | 'down' | 'start' | 'end') => spreadSelectionOrder(spreads, ids, direction, template)?.map(({ id }) => id);
  assert.deepEqual(order(['s1', 's2'], 'down'), ['s0', 's3', 's1', 's2', 's4']);
  assert.deepEqual(order(['s2', 's3'], 'up'), ['s0', 's2', 's3', 's1', 's4']);
  assert.deepEqual(order(['s2', 's3'], 'start'), ['s0', 's2', 's3', 's1', 's4']);
  assert.deepEqual(order(['s1', 's2'], 'end'), ['s0', 's3', 's1', 's2', 's4']);
  assert.equal(order(['s0', 's1'], 'down'), undefined);
  assert.equal(order(['s3', 's4'], 'up'), undefined);
  assert.equal(order([], 'end'), undefined);
});

test('spread commands distinguish a selected split spread, an asset, the cover and stale selections', () => {
  const sheets = spreads.map((sheet, i) => i === 2 ? { ...sheet, split: true as const, pages: {} } : sheet);
  const sequence = pageSequence(sheets.map(sheet => layoutFootprint(sheet, template.spreads)), template.format);
  const state = (ids: string[], cover = false) => spreadCommandState({ spreads: sheets, template, sequence }, sheets[2], ids, cover);
  assert.equal(state(['s2']).enabled['swap-pages'], true);
  assert.equal(state(['s1', 's2']).enabled['swap-pages'], false);
  assert.equal(state(['s0', 's2']).enabled['duplicate-spread'], false);
  assert.equal(state(['s2', 'missing']).enabled['delete-spread'], false);
  assert.deepEqual(Object.entries(state([]).enabled).filter(([, enabled]) => enabled).map(([id]) => id), ['add-spread']);
  assert.equal(Object.values(state(['s2'], true).enabled).some(Boolean), false);
  assert.equal(insertionAfter(sheets[4], sheets, template), 4);
  assert.equal(insertionAfter(sheets[1], sheets, template), 2);
});

test('separated spreads can be grouped at either end even when a one-step move would displace a fixed page', () => {
  const ids = ['s1', 's3'];
  const { enabled } = spreadCommandState({ spreads, template }, spreads[1], ids);
  for (const direction of ['up', 'down'] as const) assert.equal(enabled[`move-spread-${direction}`], false);
  for (const direction of ['start', 'end'] as const) {
    assert.equal(enabled[`move-spread-${direction}`], true);
    assert.deepEqual(spreadSelectionOrder(spreads, ids, direction, template)?.map(sheet => sheet.id),
      direction === 'start' ? ['s0', 's1', 's3', 's2', 's4'] : ['s0', 's2', 's1', 's3', 's4']);
  }
});

test('an edge move cannot fall back to the opposite end when the selection includes a fixed page', () => {
  for (const [direction, ids] of [['end', ['s0', 's2']], ['start', ['s2', 's4']]] as const) {
    const { enabled } = spreadCommandState({ spreads, template }, spreads[2], [...ids]);
    assert.equal(enabled[`move-spread-${direction}`], false);
    assert.equal(spreadSelectionOrder(spreads, ids, direction, template), undefined);
    // With one unselected spread there is no interior slot.
    const short = direction === 'end' ? spreads.slice(0, 3) : spreads.slice(-3);
    assert.equal(spreadSelectionOrder(short, ids, direction, template), undefined);
  }
});
