import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { Issue, RenderStatus } from '../src/render-status';
import { mm, pdfPoints, printFormat } from '../src/format';
import { printPlan } from '../src/print-plan';

type Ready = Extract<RenderStatus, { state: 'ready' }>;
const status = (more: Partial<Ready> = {}, output: object = {}) => ({
  state: 'ready', pages: 2, warnings: [], errors: [], flow: {}, anchors: [],
  units: [{ side: 'right', spread: 'a', where: 'Page 1' }, { side: 'left', spread: 'b', where: 'Page 2' }],
  template: { formatId: 'main', format: printFormat({ label: 'Main', trim: { width: mm(200), height: mm(100) }, bleed: mm(3), safe: mm(5), pageCount: { min: 2, max: 200, step: 2 }, output }) }, ...more,
}) as unknown as Ready;

test('the plan of a print: paper in mm, trim boxes in points, and the pages whose originals are missing', () => {
  const missing = (more: Partial<Issue>): Issue => ({ message: 'Gone.', code: 'source-unavailable', ...more });
  const plan = printPlan(status({ errors: [missing({ spread: 'b' }), { message: 'Other.', code: 'photo-decode-failed', spread: 'a' }] }, { transparency: 'forbid', maxFileSize: 5e6 }));
  assert.equal(plan.height, 106);
  assert.deepEqual(plan.pages.map(({ where, unavailable }) => [where, unavailable]), [['Page 1', false], ['Page 2', true]]);
  for (const { trim } of plan.pages) assert.deepEqual([trim.y, trim.width, trim.height], [3, 200, 100].map(pdfPoints));
  assert.deepEqual([plan.forbidTransparency, plan.maxFileSize, plan.errors.length], [true, 5e6, 2]);
  // One that names no spread may be on any page.
  assert.deepEqual(printPlan(status({ errors: [missing({})] })).pages.map(({ unavailable }) => unavailable), [true, true]);
  assert.throws(() => printPlan(status({ units: [] })), /no spreads yet/);
});
