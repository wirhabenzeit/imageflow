import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { PDFDocument } from 'pdf-lib';
import { _electron } from 'playwright-core';
import { closeApp, copySpreadStarter, testBook } from './ui-actions.mjs';
import { copySample } from '../desktop/sample-book.mjs';

// Export Proof: the Photobook starter's spreads, kept together, on A4 sheets at each density; and faster than the
// print PDF of the same book. Then a template whose photo box draws through a callback and whose picture never
// finishes: the callback's photo is proof sized too, and the stalled picture fails alone, by the clock.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build/proof-'));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  // The starter, with its cover laid out, so the proof can include it (F-061).
  const proofBook = join(work, 'Proof.imageflow');
  await copySample(join(root, 'sample/starter'), proofBook);
  const projectFile = join(proofBook, 'project.json');
  const starter = JSON.parse(await readFile(projectFile, 'utf8'));
  // Its photo is one the spreads place too, so the proof of the cover loads it as the spreads' sheets do.
  const coverPhoto = starter.spreads.flatMap((spread) => Object.values(spread.boxes ?? {})).find((box) => box.photo)?.photo;
  assert.ok(coverPhoto, 'the starter places a photo');
  starter.cover = { definition: 'wrapPhoto', params: { title: 'Proof' }, boxes: { hero: { params: {}, photo: coverPhoto } }, elements: {} };
  // The proof is named by the book's title, not its file (#441), with what a file name cannot hold replaced.
  starter.title = 'Senja: Field / Notes';
  await writeFile(projectFile, JSON.stringify(starter, null, 2) + '\n');
  const page = await testBook(app, proofBook);
  await page.waitForFunction(() => window.imageflow.currentProject);
  await page.locator('.canvas iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  const spreads = await page.evaluate(async () => (await window.imageflow.currentProject()).value.project.spreads.length);
  // The save panel answers with `value` spreads per sheet and whether to include the cover, or is cancelled.
  const answer = async (filePath, value, canceled = false, cover = false) => app.evaluate(({ dialog }, { filePath, value, canceled, cover }) => {
    globalThis.proofPrompts = [];
    dialog.showSaveDialog = async (_owner, options) => { globalThis.proofPrompts.push(options); return { canceled, filePath, values: [value, cover] }; };
    dialog.showMessageBox = async () => ({ response: 1 });
  }, { filePath, value, canceled, cover });
  const run = (surface) => page.evaluate(async (surface) => {
    const { value } = await window.imageflow.currentProject();
    const started = performance.now();
    const result = await window.imageflow.exportBook(value.id, surface);
    return { result, ms: performance.now() - started };
  }, surface);

  const times = {};
  for (const perPage of [1, 4, 12]) {
    const output = join(work, 'proof-' + perPage + '.pdf');
    await answer(output, perPage);
    const { result, ms } = await run('proof');
    times[perPage] = ms;
    assert.ok(result.value, JSON.stringify(result));
    assert.deepEqual(result.value.errors.filter(({ code }) => /photo/.test(code ?? '')), [], 'every photo loads at its proof size');
    const prompts = await app.evaluate(() => globalThis.proofPrompts);
    assert.equal(prompts.length, 1, 'One panel asks for the density and the destination');
    assert.deepEqual(prompts[0].control.choices.map(({ label }) => label), ['1', '4', '12']);
    assert.deepEqual(prompts[0].controls.map(({ label }) => label), ['Spreads per sheet', 'Include cover'], 'The starter has a cover to include');
    // Leaving the cover out is remembered too: the panel after the first offers it unchecked.
    if (perPage !== 1) assert.equal(prompts[0].controls[1].value, false, 'the cover choice is remembered');
    assert.match(prompts[0].note, /not for print/, 'the panel\'s note is about the proof as a whole');
    assert.match(prompts[0].defaultPath, /\/Senja- Field - Notes - Proof\.pdf$/);
    const pdf = await PDFDocument.load(await readFile(output));
    assert.equal(pdf.getPageCount(), Math.ceil(spreads / perPage), 'spreads per sheet: ' + perPage);
    const { width, height } = pdf.getPage(0).getSize();
    assert.ok(Math.abs(Math.max(width, height) - 841.9) < 2 && Math.abs(Math.min(width, height) - 595.3) < 2, 'A4 sheets: ' + width + ' × ' + height);
    assert.match(pdf.getTitle() ?? '', /Proof/);
  }
  // With the cover (F-061): the whole wrap on an A4 sheet of its own, first, before the spreads' sheets.
  const covered = join(work, 'proof-cover.pdf');
  await answer(covered, 12, false, true);
  const coverRequests = [];
  const watchCover = (window) => window.on('request', (request) => { if (/\/(proof-)?photo\//.test(request.url())) coverRequests.push(request.url()); });
  app.on('window', watchCover);
  const withCover = await run('proof');
  app.off('window', watchCover);
  assert.deepEqual(withCover.result.value.errors.filter(({ code }) => /photo/.test(code ?? '')), [], 'the cover photo loads at its proof size');
  assert.ok(coverRequests.some((url) => url.includes('/proof-photo/' + coverPhoto + '/')), 'the cover\'s photo loads: ' + coverRequests.length + ' requests');
  for (const url of coverRequests) assert.match(url, /\/proof-photo\/[\w-]+\/(512|1024|1536|2048)$/, 'Every photo is proof sized: ' + url);
  assert.ok(withCover.result.value, JSON.stringify(withCover.result));
  assert.equal(withCover.result.value.warnings.filter(({ code }) => code === 'proof-cover-unavailable').length, 0, JSON.stringify(withCover.result.value.warnings));
  const coverPdf = await PDFDocument.load(await readFile(covered));
  assert.equal(coverPdf.getPageCount(), Math.ceil(spreads / 12) + 1, 'the cover adds one sheet');
  const first = coverPdf.getPage(0).getSize();
  assert.ok(Math.abs(Math.max(first.width, first.height) - 841.9) < 2 && Math.abs(Math.min(first.width, first.height) - 595.3) < 2, 'the cover sheet is A4: ' + first.width + ' × ' + first.height);
  // The choice is remembered with the density.
  await answer(join(work, 'cancel.pdf'), 12, true);
  await run('proof');
  assert.equal((await app.evaluate(() => globalThis.proofPrompts))[0].controls[1].value, true);
  // The density is remembered for the next proof, and a cancelled panel does not change it.
  await answer(join(work, 'cancel.pdf'), 1, true);
  assert.equal((await run('proof')).result.value, null, 'Cancel saves nothing');
  assert.equal((await app.evaluate(() => globalThis.proofPrompts))[0].control.value, 12);
  await run('proof');
  assert.equal((await app.evaluate(() => globalThis.proofPrompts))[1].control.value, 12);
  await assert.rejects(readFile(join(work, 'cancel.pdf')), { code: 'ENOENT' });

  await answer(join(work, 'print.pdf'), 1);
  const print = await run();
  assert.ok(print.result.value, JSON.stringify(print.result));

  const story = join(work, 'Callback.imageflow');
  await copySpreadStarter(story);
  const source = join(story, 'template', 'index.tsx');
  const template = await readFile(source, 'utf8');
  const plain = `<ctx.PhotoBox id="hero" rect={ctx.geometry.page(photo, 'bleed')} />`;
  assert.ok(template.includes(plain));
  await writeFile(source, template.replace(/^import \{ /, 'import { RenderedImage, ').replace(plain, `<ctx.PhotoBox id="hero" rect={ctx.geometry.page(photo, 'bleed')}>{(photo) =>
    <svg width={photo.box.width} height={photo.box.height}><image className="proof-callback" href={photo.src} x={photo.image.x} y={photo.image.y}
      width={photo.image.width} height={photo.image.height} preserveAspectRatio="none" /></svg>}</ctx.PhotoBox>
    <RenderedImage label="Stalled" inputs={{}} style={{ position: 'absolute', left: '10mm', top: '10mm', width: '20mm', height: '20mm' }}
      draw={() => new Promise(() => {})} />`));
  await app.evaluate(({ dialog }) => {
    const show = dialog.showMessageBox.bind(dialog);
    dialog.showMessageBox = (...args) => args.at(-1)?.message === 'Trust this book’s template?' ? Promise.resolve({ response: 0 }) : show(...args);
  });
  const callbackPage = await testBook(app, story);
  await callbackPage.locator('.canvas iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  const requested = [];
  const watch = (window) => window.on('request', (request) => {
    if (/\/(proof-)?photo\//.test(request.url()) && /[?&]view=(?:cover-)?proof(?:&|$)/.test(window.url())) requested.push(request.url());
  });
  app.on('window', watch);
  await answer(join(work, 'callback.pdf'), 1);
  const callback = await callbackPage.evaluate(async () => {
    const started = performance.now();
    const result = await window.imageflow.exportBook((await window.imageflow.currentProject()).value.id, 'proof');
    return { result, ms: performance.now() - started };
  });
  app.off('window', watch);
  assert.ok(callback.result.value, JSON.stringify(callback.result));
  const failed = callback.result.value.errors.filter(({ code }) => code === 'rendered-image-failed');
  assert.ok(failed.length >= 1 && failed.every(({ message }) => /Stalled/.test(message)), JSON.stringify(callback.result.value.errors));
  assert.ok(callback.ms < 150_000, 'The stalled picture times out alone: ' + Math.round(callback.ms) + ' ms');
  assert.ok(requested.length, 'The proof loads photos');
  for (const url of requested) assert.match(url, /\/proof-photo\/[\w-]+\/(512|1024|1536|2048)$/, 'Every photo is proof sized: ' + url);

  console.log('Proof export passed: ' + spreads + ' spreads; proof ' + Object.entries(times).map(([n, ms]) => n + '-up ' + Math.round(ms) + ' ms').join(', ') +
    '; print PDF ' + Math.round(print.ms) + ' ms; ' +
    'a callback photo box loads proof-sized photos and a stalled picture fails alone after ' + Math.round(callback.ms / 1000) + ' s.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
