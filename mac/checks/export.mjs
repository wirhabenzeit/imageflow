// Opens the app on a disposable starter book and passes the window chrome of the toolbar's right half through
// its paces: the book check (the status bar's badge and findings popover, whose places navigate), the print
// export (content PDF of the starter copy into a temp folder, progress while it renders, a valid multi-page PDF),
// the zoom relative to print size (Actual Size is the physical page size on this display, Fit returns), and
// Focus Mode (hides the three panels and restores their modes). Then, on a book that the app edits itself, without the document service: the design
// proof with its cover, its choices, the question before a PDF whose original is gone, and what the export leaves in the Book check.
// Usage: npm run build && bash mac/build.sh && node mac/checks/export.mjs [--webkit] (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { cp, mkdtemp, readFile, realpath, rm, stat } from 'node:fs/promises';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const { PDFDocument } = createRequire(resolve('package.json'))('pdf-lib');
const dir = await mkdtemp(join(tmpdir(), 'imageflow-export-'));
const webkit = process.argv.includes('--webkit');
const child = spawn(resolve(webkit ? '.build/mac-webkit' : '.build/mac', 'ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
output.on('line', line => {
  if (line.startsWith('TEST ')) pending?.(JSON.parse(line.slice(5)));
  else if (process.env.VERBOSE) console.error(line);
});
function request(command) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + command.cmd)), 30000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
async function until(what, read, ok, timeout = 120000) {
  const deadline = Date.now() + timeout;
  let value;
  do {
    value = await read();
    if (ok(value)) return value;
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error('Timed out waiting for ' + what + ': ' + JSON.stringify(value));
}
const item = (chrome, id) => chrome.items.find(entry => entry.id === id);

try {
  await until('the app to settle', () => request({ cmd: 'sidebar', op: 'state' }), s => s.ready && s.rendered);

  // The toolbar carries the new items, and the status line no longer says "Spread N ·".
  const chrome = await request({ cmd: 'chrome' });
  for (const id of ['export', 'focus', 'sidebar', 'inspector', 'zoom']) assert.ok(item(chrome, id), id + ' is in the toolbar');
  assert.equal(chrome.assetsToggle.visible, true, 'the asset panel is toggled in the status bar');
  assert.ok(!/^Spread \d+ ·/.test(chrome.status), 'the status line has no spread prefix: ' + chrome.status);
  // The export button carries a visible menu arrow with the content and cover PDF items.
  assert.equal(item(chrome, 'export').arrow, true, 'the export menu arrow is visible in the toolbar');
  const exportMenu = await request({ cmd: 'toolbarMenu', op: 'titles', id: 'export' });
  assert.deepEqual(exportMenu.titles, ['Export Content PDF…', 'Export Cover PDF…', 'Export Proof…'], 'the export arrow offers the PDFs: ' + JSON.stringify(exportMenu.titles));

  // The book check: findings arrive, the badge counts them, the popover lists them and a place navigates.
  const checked = await until('the book check', () => request({ cmd: 'check', op: 'state' }), s => s.ready && !s.checking);
  assert.equal(checked.state, 'ready');
  assert.ok(checked.findings.length > 0, 'the starter book has findings');
  assert.match(checked.badge, /warning|error/, 'the badge counts the findings: ' + checked.badge);
  assert.match((await request({ cmd: 'chrome' })).badge, /warning|error/);
  const opened = await request({ cmd: 'check', op: 'open' });
  assert.equal(opened.popover, true, 'the badge opens the findings popover');
  const target = checked.findings[0].places.length > 0;
  assert.ok(target, 'a finding names its places');
  assert.ok(opened.stepCount >= 2, 'the findings offer places to step through: ' + opened.stepCount);
  // The ‹ › stepper visits each finding's place on the canvas and keeps the popover open.
  const firstStep = await request({ cmd: 'check', op: 'next' });
  assert.equal(firstStep.position, '1 of ' + opened.stepCount, 'the stepper starts at the first finding');
  assert.equal(firstStep.popover, true, 'stepping through findings keeps the popover open');
  if (typeof opened.stops[0].sheet === 'number') assert.equal(firstStep.selected, opened.stops[0].sheet, 'the first finding is shown on the canvas');
  const secondStep = await request({ cmd: 'check', op: 'next' });
  assert.equal(secondStep.position, '2 of ' + opened.stepCount, 'Next moves to the second finding');
  assert.equal(secondStep.popover, true, 'the popover stays open on the second finding');
  if (typeof opened.stops[1].sheet === 'number') assert.equal(secondStep.selected, opened.stops[1].sheet, 'the second finding is shown on the canvas');
  const backStep = await request({ cmd: 'check', op: 'previous' });
  assert.equal(backStep.position, '1 of ' + opened.stepCount, 'Previous goes back to the first finding');
  if (typeof opened.stops[0].sheet === 'number') assert.equal(backStep.selected, opened.stops[0].sheet, 'Previous shows the first finding on the canvas');
  await request({ cmd: 'check', op: 'go' });
  const went = await until('the popover to close', () => request({ cmd: 'check', op: 'state' }), s => !s.popover, 10000);
  const place = checked.findings[0].places[0];
  assert.ok(place, 'the first place');
  await until('the navigation', () => request({ cmd: 'sidebar', op: 'state' }), s => s.ready);

  // Export: the content PDF of the starter copy.
  const info = await request({ cmd: 'export', op: 'state' });
  assert.ok(info.title, 'the book info arrived');
  const pdfPath = join(dir, 'content.pdf');
  await request({ cmd: 'export', op: 'run', path: pdfPath });
  const started = await request({ cmd: 'chrome' });
  assert.equal(item(started, 'export').exporting, true, 'the toolbar shows the export running');
  assert.equal(item(started, 'export').arrow, true, 'the export arrow stays visible while exporting');
  const finished = await until('the export', () => request({ cmd: 'export', op: 'state' }), s => !s.exporting, 240000);
  assert.match(finished.outcome, /^saved:/, 'the export saved: ' + JSON.stringify(finished));
  assert.match(finished.status, /PDF saved/);
  assert.ok((await stat(pdfPath)).size > 10000, 'the PDF has content');
  const pdf = await PDFDocument.load(await readFile(pdfPath));
  assert.ok(pdf.getPageCount() >= 5, 'a multi-page PDF: ' + pdf.getPageCount());
  const page = pdf.getPage(0);
  assert.ok(page.getWidth() > 200 && page.getHeight() > 200);
  if (finished.hasCover) {
    const coverPath = join(dir, 'cover.pdf');
    await request({ cmd: 'export', op: 'run', surface: 'cover', path: coverPath });
    await until('the cover export', () => request({ cmd: 'export', op: 'state' }), s => !s.exporting, 240000);
    assert.equal((await PDFDocument.load(await readFile(coverPath))).getPageCount(), 1, 'the cover PDF is one page');
  }

  // A running export can be cancelled and leaves no file.
  const cancelPath = join(dir, 'cancelled.pdf');
  await request({ cmd: 'export', op: 'run', path: cancelPath });
  await until('the export to run', () => request({ cmd: 'export', op: 'state' }), s => s.exporting);
  await request({ cmd: 'export', op: 'cancel' });
  const cancelled = await until('the cancel', () => request({ cmd: 'export', op: 'state' }), s => !s.exporting, 120000);
  assert.equal(cancelled.outcome, 'cancelled');
  await assert.rejects(stat(cancelPath), 'a cancelled export saves nothing');

  // Zoom is relative to print size.
  const fit = await request({ cmd: 'zoom', op: 'state' });
  assert.equal(fit.fitted, true);
  assert.equal(fit.label, 'Fit');
  assert.equal(item(await request({ cmd: 'chrome' }), 'zoom').fitEnabled, true, 'the Fit label is not a disabled control');
  assert.ok(fit.sheetWidthMM > 100, 'the print size is known');
  const actual = await request({ cmd: 'zoom', op: 'actual' });
  assert.equal(actual.fitted, false);
  assert.ok(Math.abs(actual.percent - 100) < 0.5, 'Actual Size is 100%: ' + actual.percent);
  assert.equal(actual.label, '100%');
  const physical = actual.sheetWidthMM * actual.pointsPerMM;
  assert.ok(Math.abs(actual.sheetWidthPoints - physical) < 2, `the sheet is ${physical} pt wide: ${actual.sheetWidthPoints}`);
  const zoomedIn = await request({ cmd: 'zoom', op: 'in' });
  assert.ok(zoomedIn.percent > 105, 'zooming in grows past 100%');
  const back = await request({ cmd: 'zoom', op: 'fit' });
  assert.equal(back.fitted, true);
  assert.equal(back.label, 'Fit');

  // Focus Mode hides the three panels and restores their modes.
  const before = await request({ cmd: 'chrome' });
  const focused = await request({ cmd: 'focus' });
  assert.equal(focused.focus, true);
  const hidden = await request({ cmd: 'chrome' });
  assert.deepEqual([hidden.sidebarMode, hidden.assetsMode, hidden.inspectorMode], ['hidden', 'hidden', 'hidden']);
  await request({ cmd: 'focus' });
  const restored = await request({ cmd: 'chrome' });
  assert.deepEqual([restored.sidebarMode, restored.assetsMode, restored.inspectorMode],
    [before.sidebarMode, before.assetsMode, before.inspectorMode]);
  console.log('ok   the exports of the document service, the zoom and Focus Mode');
} finally {
  child.stdin.end();
  try { process.kill(-child.pid, 'SIGTERM'); } catch { /* gone */ }
  await Promise.race([exited, sleep(5000)]);
  try { process.kill(-child.pid, 'SIGKILL'); } catch { /* gone */ }
  await rm(dir, { recursive: true, force: true });
}

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-proof-'))), book = join(work, 'copies/Proof.imageflow');
await cp('sample/starter', book, { recursive: true });
await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });
const own = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--work', join(work, 'app'), '--user-data', join(work, 'data'), '--copies', join(work, 'copies'), '--book', book,
  '--use-mock-keychain', '--disable-background-networking', '-ApplePersistenceIgnoreState', 'YES'],
{ env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: join(work, 'user') }, stdio: ['pipe', 'ignore', 'pipe'] });
const ended = new Promise(done => own.once('exit', done)), waiting = new Map();
let log = '', count = 0;
own.stdin.on('error', () => {});
createInterface({ input: own.stderr }).on('line', line => {
  if (!line.startsWith('TEST ')) { log += line + '\n'; return; }
  const reply = JSON.parse(line.slice(5));
  waiting.get(reply.id)?.(reply);
});
const ask = command => new Promise((done, fail) => {
  const id = ++count, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command))), 40_000);
  waiting.set(id, reply => { waiting.delete(id); clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
  own.stdin.write(JSON.stringify({ ...command, id }) + '\n');
});
const tell = command => ask({ cmd: 'window', book: 'Proof', command }), state = () => tell({ cmd: 'export', op: 'state' }), checked = () => tell({ cmd: 'check', op: 'state' });
const ends = () => until('the export', state, now => !now.exporting && now.outcome, 120_000);
/** The sizes of its pages in mm. */
const pages = async path => (await PDFDocument.load(await readFile(path))).getPages().map(page => [page.getWidth(), page.getHeight()].map(side => Math.round(side / 72 * 25.4)));
if (!webkit) try {
  await until('the book', async () => {
    await ask({ cmd: 'press', title: 'Not Now' }).catch(() => {});
    return tell({ cmd: 'sidebar', op: 'state' }).catch(error => ({ error: String(error) }));
  }, now => now.ready && now.rendered);
  const list = await tell({ cmd: 'sidebar', op: 'state' }), spreads = list.ids.filter(id => !id.startsWith('.')).length;
  const first = await until('what can be exported', state, now => now.canProof);
  assert.deepEqual([first.perSheet, first.withCover, first.hasCover], [4, true, true]);

  // Four spreads to a sheet, after the cover on its own: the shared page lays them out on A4.
  const proof = join(work, 'proof.pdf');
  await tell({ cmd: 'export', op: 'run', surface: 'proof', path: proof });
  const saved = await ends();
  assert.equal(saved.outcome, 'saved:' + proof, log.slice(-2000));
  assert.match(saved.status, /^Proof saved\./);
  const sizes = await pages(proof);
  assert.equal(sizes.length, 1 + Math.ceil(spreads / 4));
  assert.ok(sizes.every(size => size.sort((a, b) => a - b).join() === '210,297'), JSON.stringify(sizes));
  // Another density, without the cover. The choices are offered again.
  const dense = join(work, 'dense.pdf');
  await tell({ cmd: 'export', op: 'run', surface: 'proof', path: dense, perSheet: 12, cover: false });
  const second = await ends();
  assert.deepEqual([(await pages(dense)).length, second.perSheet, second.withCover], [Math.ceil(spreads / 12), 12, false]);
  console.log('ok   a proof of ' + spreads + ' spreads: ' + sizes.length + ' sheets with the cover, ' + saved.status);

  // An original goes: the export asks first, and Cancel saves nothing.
  const { photoPlaces } = await tell({ cmd: 'assets', op: 'state' }), placed = Object.keys(photoPlaces).find(id => photoPlaces[id].length);
  const index = JSON.parse(await readFile(join(book, 'photos.json'), 'utf8'));
  await until('the previews', () => tell({ cmd: 'sidebar', op: 'state' }), now => now.ready);
  await rm(join(book, index[placed].path));
  await until('the photo is missed', async () => (await tell({ cmd: 'assets', op: 'state' })).sourceStates[placed], now => now && now !== 'available', 30_000);
  const print = join(work, 'print.pdf'), asks = () => until('the question', state, now => now.question.length, 120_000);
  await tell({ cmd: 'export', op: 'run', path: print, asks: true });
  const { question } = await asks();
  assert.equal(question[0], 'Export PDF with cached previews?', JSON.stringify(question));
  assert.match(question[1], /: 1 photo on \d+ spreads? will print from cached previews\.$/);
  assert.match(question[2], /ORIGINAL UNAVAILABLE/);
  await tell({ cmd: 'export', op: 'answer', exports: false });
  assert.equal((await ends()).outcome, 'cancelled');
  await assert.rejects(stat(print), 'nothing was saved');

  // Export Anyway: the notice counts the preview, and the findings are the Book check of this book, with what was known of its cover.
  await tell({ cmd: 'check', op: 'run' });
  const before = await until('the Book check', checked, now => now.ready && !now.checking);
  await tell({ cmd: 'export', op: 'run', path: print, asks: true });
  await asks();
  await tell({ cmd: 'export', op: 'answer', exports: true });
  const done = await ends(), after = await checked();
  assert.equal(done.outcome, 'saved:' + print);
  assert.match(done.status, /^PDF saved\. .*in Book check\./);
  assert.equal((await pages(print)).length > spreads, true, 'spreads of two pages each');
  const codes = report => report.findings.map(({ code, severity }) => severity + ' ' + code).sort();
  assert.equal(after.checking, false);
  assert.ok(codes(after).some(code => code === 'error source-unavailable'), JSON.stringify(codes(after)));
  console.log('ok   the question: ' + question[1] + '\n     ' + done.status + '\n     the check: ' + codes(before).join(', ') + '\n     the export: ' + codes(after).join(', '));
  console.log('export check passed');
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + log.slice(-3000));
  process.exitCode = 1;
} finally {
  own.stdin.end();
  own.kill('SIGTERM');
  await Promise.race([ended, sleep(5000)]);
  own.kill('SIGKILL');
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
