import assert from 'node:assert/strict';
import { test } from 'node:test';
import { spreadCommandState, insertionAfter } from '../src/spread-commands';
import { layoutFootprint } from '../src/layouts';
import { mm, pageSequence, printFormat } from '../src/format';
import type { FacingFormat } from '../src/format';
import { spreadMoves, spreadOrder, spreadSelectionOrder } from '../src/spread-order';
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

test('moves use final indices, preserve content and do not mutate the input', () => {
  const before = structuredClone(spreads);
  assert.deepEqual(spreadOrder(spreads, 's1', 3, template)?.map(({ id }) => id), ['s0', 's2', 's3', 's1', 's4']);
  assert.deepEqual(spreadOrder(spreads, 's3', 1, template)?.map(({ id }) => id), ['s0', 's3', 's1', 's2', 's4']);
  assert.deepEqual(spreads, before);
  assert.equal(spreadOrder(spreads, 's1', 3, template)?.[3], spreads[1]);
  // The fixture is below its minimum page count; that does not prevent reordering.
});

test('end pages stay fixed and interior spreads cannot cross them', () => {
  for (let from = 0; from < spreads.length; from++) {
    for (let to = 0; to < spreads.length; to++) {
      const allowed = from !== to && from > 0 && from < 4 && to > 0 && to < 4;
      assert.equal(!!spreadOrder(spreads, spreads[from].id, to, template), allowed, `${from} → ${to}`);
    }
  }
});

test('unchanged, missing and out-of-range moves offer no edit', () => {
  for (const target of [-1, 1, 5, 1.5, NaN]) assert.equal(spreadOrder(spreads, 's1', target, template), undefined);
  assert.equal(spreadOrder(spreads, 'missing', 2, template), undefined);
});

test('full-spread books can reorder into either end', () => {
  const full = spreads.map((spread) => ({ ...spread, definition: 'body' }));
  for (const delivery of ['pages', 'spreads'] as const) {
    const format = { ...facing, structure: { ...facing.structure, ends: 'inside-covers' as const, delivery } };
    assert.deepEqual(spreadOrder(full, 's4', 0, { ...template, format })?.map(({ id }) => id), ['s4', 's0', 's1', 's2', 's3']);
    assert.deepEqual(spreadOrder(full, 's0', 4, { ...template, format })?.map(({ id }) => id), ['s1', 's2', 's3', 's4', 's0']);
  }
});

test('a book with two misplaced end pages can be repaired one move at a time', () => {
  const broken = [spreads[1], spreads[0], spreads[2], spreads[4], spreads[3]];
  const openingFixed = spreadOrder(broken, 's0', 0, template);
  assert.deepEqual(openingFixed?.map(({ id }) => id), ['s0', 's1', 's2', 's4', 's3']);
  assert.deepEqual(spreadOrder(openingFixed!, 's4', 4, template), spreads);
});

test('existing placement errors do not block unrelated moves or trade away valid end pages', () => {
  const broken = spreads.map((spread, i) => i === 2 ? { ...spread, definition: 'opening' } : spread);
  assert.deepEqual(spreadOrder(broken, 's1', 3, template)?.map(({ id }) => id), ['s0', 's2', 's3', 's1', 's4']);
  // This would fix the second opening page but displace the previously valid first one.
  assert.equal(spreadOrder(broken, 's2', 0, template), undefined);
  assert.equal(spreadOrder(broken, 's4', 3, template), undefined);
});

test('single pages incompatible with the delivery format do not freeze full-spread moves', () => {
  const format = { ...facing, structure: { ...facing.structure, delivery: 'spreads' as const } };
  assert.deepEqual(spreadOrder(spreads, 's1', 3, { ...template, format })?.map(({ id }) => id), ['s0', 's2', 's3', 's1', 's4']);
});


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

test('the moves of a whole book are the ones asking for each spread gives', () => {
  // Every arrangement of up to five units, with ends in and out of place, under each kind of position rule.
  const format = (more: object) => printFormat({ label: 'Test', trim: { width: mm(100), height: mm(100) }, bleed: mm(3), safe: mm(5),
    pageCount: { min: 2, max: 100, step: 2 }, ...more });
  const layouts = { opening: { span: 'page', sides: ['right'] }, body: { span: 'spread' }, closing: { span: 'page', sides: ['left'] }, page: { span: 'page' } };
  const kinds = Object.keys(layouts);
  let compared = 0;
  for (const rule of [format({}), format({ ends: 'inside-covers' })]) {
    const book = { spreads: layouts, format: rule } as unknown as typeof template;
    for (let count = 0; count <= 5; count++) for (let code = 0; code < kinds.length ** count; code++) {
      const list = Array.from({ length: count }, (_, index) => ({ id: 's' + index, definition: kinds[Math.floor(code / kinds.length ** index) % kinds.length] })) as typeof spreads;
      const asked = list.map(({ id }) => ({
        movable: list.some((_, target) => !!spreadOrder(list, id, target, book)),
        ...Object.fromEntries((['up', 'down', 'start', 'end'] as const).map((direction) => [direction, !!spreadSelectionOrder(list, [id], direction, book)])),
      }));
      assert.deepEqual(spreadMoves(list, book), asked, list.map(({ definition }) => definition).join(' '));
      compared += count;
    }
  }
  assert.equal(compared, 2 * (4 + 2 * 16 + 3 * 64 + 4 * 256 + 5 * 1024));
});
