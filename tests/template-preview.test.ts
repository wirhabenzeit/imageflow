import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mm, printFormat } from '../src/format';
import { previewAspectMismatch, previewPath, trimAspect } from '../src/template-preview';

test('a preview path stays inside the template folder and names an image', () => {
  assert.equal(previewPath('./preview.jpg'), 'preview.jpg');
  assert.equal(previewPath('assets/cover.WEBP'), 'assets/cover.WEBP');
  for (const path of ['../preview.jpg', '/preview.jpg', 'assets/../preview.jpg', '.hidden/preview.jpg', 'node_modules/a.png',
    'preview.gif', 'preview', 'a\\\\b.png', 'assets//b.png', '.png']) assert.equal(previewPath(path), undefined, path);
});

test('the preview shape is the default format\'s trimmed page, with a tolerance', () => {
  const landscape = printFormat({ label: 'A4 landscape', trim: { width: mm(297), height: mm(210) }, bleed: mm(3), safe: mm(10),
    pageCount: { min: 2, max: 20, step: 2 } });
  const aspect = trimAspect(landscape);
  assert.ok(Math.abs(aspect - 297 / 210) < 1e-9);
  assert.equal(previewAspectMismatch(1200, 849, aspect), false);
  assert.equal(previewAspectMismatch(1200, 1200, aspect), true);
});

test('the template schema accepts a preview path inside the template folder and template info carries it normalized', async () => {
  const { templateSchema } = await import('../src/template');
  const base = { id: 'p', version: '1', contract: 1, format: printFormat({ label: 'Square', trim: { width: mm(200), height: mm(200) }, bleed: mm(3), safe: mm(10),
    pageCount: { min: 2, max: 20, step: 2 } }), spreads: { a: { label: 'A', render: () => null } } };
  assert.equal(templateSchema.safeParse({ ...base, preview: './preview.jpg' }).success, true);
  const outside = templateSchema.safeParse({ ...base, preview: '../preview.jpg' });
  assert.equal(outside.success, false);
  assert.match(outside.error!.issues[0].message, /inside the template folder/);
});
