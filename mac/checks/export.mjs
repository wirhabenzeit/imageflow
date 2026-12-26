// Exports from a book that the app has open: the design proof with its choices, the question before a PDF whose original is gone, and what the export
// leaves in the Book check.
// Usage: npm run build && bash mac/build.sh && node mac/checks/export.mjs
import assert from 'node:assert/strict';
import { readFile, rm, stat } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { join, resolve } from 'node:path';
import { withApp } from './document-app.mjs';

const { PDFDocument } = createRequire(resolve('package.json'))('pdf-lib');
/** The sizes of its pages in mm. */
const pages = async (path) => (await PDFDocument.load(await readFile(path))).getPages().map((page) => [page.getWidth(), page.getHeight()].map((side) => Math.round(side / 72 * 25.4)));

await withApp({}, async ({ book, request, until, settled, log, quit }) => {
  const state = () => request({ cmd: 'export', op: 'state' }), checked = () => request({ cmd: 'check', op: 'state' }), folder = resolve(book, '../../..');
  const ends = () => until('the export', state, (now) => !now.exporting && now.outcome, 120_000);
  const { ids } = await settled(), spreads = ids.filter((id) => !id.startsWith('.')).length;
  const first = await until('what can be exported', state, (now) => now.canProof);
  assert.deepEqual([first.perSheet, first.withCover, first.hasCover], [4, true, true]);

  // Four spreads to a sheet, after the cover on its own: the shared page lays them out on A4.
  const proof = join(folder, 'proof.pdf');
  await request({ cmd: 'export', op: 'run', surface: 'proof', path: proof });
  const saved = await ends();
  assert.equal(saved.outcome, 'saved:' + proof, log().slice(-2000));
  assert.match(saved.status, /^Proof saved\./);
  const sizes = await pages(proof);
  assert.equal(sizes.length, 1 + Math.ceil(spreads / 4));
  assert.ok(sizes.every((size) => size.sort((a, b) => a - b).join() === '210,297'), JSON.stringify(sizes));
  // Another density, without the cover. The choices are offered again.
  const dense = join(folder, 'dense.pdf');
  await request({ cmd: 'export', op: 'run', surface: 'proof', path: dense, perSheet: 12, cover: false });
  const second = await ends();
  assert.deepEqual([(await pages(dense)).length, second.perSheet, second.withCover], [Math.ceil(spreads / 12), 12, false]);
  console.log('ok   a proof of ' + spreads + ' spreads: ' + sizes.length + ' sheets with the cover, ' + saved.status);

  // An original goes: the export asks first, and Cancel saves nothing.
  const { photoPlaces } = await request({ cmd: 'assets', op: 'state' }), placed = Object.keys(photoPlaces).find((id) => photoPlaces[id].length);
  await rm(join(book, JSON.parse(await readFile(join(book, 'photos.json'), 'utf8'))[placed].path));
  await until('the photo is missed', async () => (await request({ cmd: 'assets', op: 'state' })).sourceStates[placed], (now) => now && now !== 'available', 30_000);
  // An export ends when the book changes under it, so the loss has to have arrived everywhere: a check that knows of it has run to its end.
  await request({ cmd: 'check', op: 'run' });
  await until('the Book check', checked, (now) => now.ready && !now.checking && now.findings.some(({ code }) => code === 'source-unavailable'));
  await settled();
  const print = join(folder, 'print.pdf'), asks = () => until('the question', state, (now) => now.question.length, 120_000);
  await request({ cmd: 'export', op: 'run', path: print, asks: true });
  const { question } = await asks();
  assert.equal(question[0], 'Export PDF with cached previews?', JSON.stringify(question));
  assert.match(question[1], /: 1 photo on \d+ spreads? will print from cached previews\.$/);
  assert.match(question[2], /ORIGINAL UNAVAILABLE/);
  await request({ cmd: 'export', op: 'answer', exports: false });
  assert.equal((await ends()).outcome, 'cancelled');
  await assert.rejects(stat(print), 'nothing was saved');

  // Export Anyway: the notice counts the preview, and the findings are in the Book check.
  await request({ cmd: 'export', op: 'run', path: print, asks: true });
  await asks();
  await request({ cmd: 'export', op: 'answer', exports: true });
  const done = await ends(), after = await checked();
  assert.equal(done.outcome, 'saved:' + print);
  assert.match(done.status, /^PDF saved\. .*in Book check\./);
  assert.ok((await pages(print)).length > spreads, 'spreads of two pages each');
  assert.equal(after.checking, false);
  assert.ok(after.findings.some(({ code, severity }) => severity === 'error' && code === 'source-unavailable'), JSON.stringify(after.findings));
  // The panel lists them as it lists a check's: a problem by its title, its places by name and page.
  const missing = after.rows.find(row => row.level === 'error' && row.places.some(([name, page]) => name && page));
  assert.ok(missing && missing.title !== 'Source unavailable', JSON.stringify(after.rows));
  console.log('ok   the question: ' + question[1] + '\n     ' + done.status);
  await quit();
});
