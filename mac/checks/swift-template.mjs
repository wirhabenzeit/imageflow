// The part of swift-document.mjs about the template: Swift compiles it, once for each state of it, and everything that draws a sheet draws from that.
// The document service's own esbuild is a script that only notes that it was started. So what the window, the previews, the Book check and the export show here
// can only come from the bundle that Swift made.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { chmod, readFile, readdir, rename, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import sharp from 'sharp';
import { windowOf } from './swift-document-edits.mjs';

const broken = '\nexport const broken = ;\n';

/** The colour that most of a picture has. */
async function colourOf(file) {
  const { data, info } = await sharp(await readFile(file)).removeAlpha().raw().toBuffer({ resolveWithObject: true });
  const counts = new Map();
  for (let i = 0; i < data.length; i += info.channels * 7) {
    const colour = data.toString('hex', i, i + 3);
    counts.set(colour, (counts.get(colour) ?? 0) + 1);
  }
  return '#' + [...counts].sort((a, b) => b[1] - a[1])[0][0];
}

export async function checkTemplate({ launch, copyOf, check, until, work, helper }) {
  const started = join(work, 'service-esbuild-started'), fake = join(work, 'service-esbuild');
  await writeFile(fake, `#!/bin/sh\necho "$@" >> '${started}'\nexit 1\n`);
  await chmod(fake, 0o755);
  const serviceCompiled = () => readFile(started, 'utf8').catch(() => '');
  const cache = join(work, 'template-cache');
  const entries = async () => (await readdir(join(cache, 'templates')).catch(() => [])).filter(name => name.endsWith('.templatebundle'));

  const app = launch({ ESBUILD_BINARY_PATH: fake, IMAGEFLOW_PREVIEW_CACHE: cache });
  const [folder, twin] = [await copyOf('Templates'), await copyOf('Twin')];
  const styles = join(folder, 'template/styles.css'), index = join(folder, 'template/index.tsx');
  const [style, code] = [await readFile(styles, 'utf8'), await readFile(index, 'utf8')];
  const paper = /--paper: (#[0-9a-f]{6});/.exec(style)?.[1], green = style.replace('--paper: ' + paper + ';', '--paper: #00ff00;');
  assert.notEqual(green, style, 'the starter names the colour of its paper');

  const of = book => {
    const window = windowOf(command => app.request({ cmd: 'window', book, command }), until);
    return Object.assign(window, {
      counts: async () => { const { compiled, reused } = await app.request({ cmd: 'editing', book }); return [compiled, reused]; },
      status: async () => (await window.tell({ cmd: 'chrome' })).status,
      /** The colour of the paper of a sheet of notes, in the preview that the window shows of it. A picture of the window itself is blank behind a locked screen. */
      paper: async () => {
        const name = 'spread-' + createHash('sha256').update('notebook').digest('hex') + '.png';
        for (const one of await readdir(join(app.arguments[1], 'windows')).catch(() => [])) {
          const colour = await colourOf(join(app.arguments[1], 'windows', one, name)).catch(() => undefined);
          if (colour) return colour;
        }
      },
      /** Which state of the book the live sheet was drawn from. */
      drawn: () => window.evaluate(`JSON.stringify(document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.revision ?? null)`),
    });
  };
  const window = of('Templates');
  const report = async () => {
    await window.tell({ cmd: 'check', op: 'run' });
    return until('the Book check', async () => { const now = await window.tell({ cmd: 'check', op: 'state' }); return now.ready && !now.checking && now; }, 120);
  };

  let message;
  await check('template: a book opens and is drawn from the bundle that Swift made', async () => {
    await app.start(folder);
    await app.page('Templates');
    await window.settled();
    await until('the previews', async () => /^Preview pass finished: \d+ sheets, (0 failures|all cached)/m.test(app.log), 90);
    assert.deepEqual(await window.counts(), [1, 0]);
    assert.equal((await entries()).length, 1);
    assert.equal(await serviceCompiled(), '');
  });
  await check('template: an edit of the book compiles nothing', async () => {
    const one = await window.findParameter();
    await window.timed(() => window.inspector('set', { key: one.key, value: one.value }));
    await app.saved('Templates');
    assert.deepEqual(await window.counts(), [1, 0]);
  });
  await check('template: a change of a template file compiles once, and the sheet shows it', async () => {
    assert.equal(await window.paper(), paper);
    const before = await window.drawn();
    await writeFile(styles, green);
    await until('the sheets on green paper', async () => await window.paper() === '#00ff00', 60);
    await until('the live sheet drawn again', async () => { const now = await window.drawn(); return now && now !== before; }, 30);
    assert.deepEqual(await window.counts(), [2, 0]);
  });
  await check('template: the Book check and the export use the same bundle', async () => {
    const { findings } = await report();
    assert.deepEqual(findings.filter(one => one.code.startsWith('template-')), []);
    const path = join(work, 'template.pdf');
    await window.tell({ cmd: 'export', op: 'run', path });
    const done = await until('exported', async () => { const now = await window.tell({ cmd: 'export', op: 'state' }); return !now.exporting && now.outcome && now; }, 180);
    assert.match(done.outcome, /^saved:/);
    assert.ok((await stat(path)).size > 10000);
    assert.deepEqual(await window.counts(), [2, 0]);
  });
  await check('template: a syntax error is said, the sheet stays, and the Book check lists it', async () => {
    const before = await window.drawn();
    await writeFile(index, code + broken);
    message = await until('the error', async () => { const now = await window.status(); return /index\.tsx/.test(now) && now; }, 30);
    assert.deepEqual([await window.drawn(), await window.paper()], [before, '#00ff00'], 'the sheet of before is still there');
    const { state, findings } = await report();
    assert.equal(state, 'error');
    assert.ok(findings.length && findings.every(one => one.code === 'template-compile-error' && one.severity === 'error'), JSON.stringify(findings));
    // The template as it is now was compiled once, whoever asks.
    assert.deepEqual(await window.counts(), [3, 0]);
  });
  await check('template: it recovers when the template is mended, and one that was compiled before is not compiled again', async () => {
    await writeFile(index, code);
    await until('the message is gone', async () => await window.status() === 'Loaded the book as it changed on disk.', 60);
    await window.settled();
    assert.deepEqual(await window.counts(), [3, 1]);
    await writeFile(styles, style);
    await until('the paper of before', async () => await window.paper() === paper, 60);
    assert.deepEqual(await window.counts(), [3, 2]);
    assert.deepEqual((await report()).findings.filter(one => one.code.startsWith('template-')), []);
  });
  await check('template: another book with the same template compiles nothing', async () => {
    await app.open(twin);
    await app.page('Twin');
    await of('Twin').settled();
    assert.deepEqual(await of('Twin').counts(), [0, 1]);
    assert.equal(await serviceCompiled(), '', 'the service bundled no template');
    assert.doesNotMatch(app.log, /The document service bundles the template/);
    await app.request({ cmd: 'quit' });
    await app.exited();
  });

  await check('template: without its helper the document service bundles the template, says so, and has the same words for an error', async () => {
    const away = helper + '.away', other = launch({ IMAGEFLOW_PREVIEW_CACHE: join(work, 'no-helper-cache') });
    await rename(helper, away);
    try {
      await other.start(twin);
      await other.page('Twin');
      const window = windowOf(command => other.request({ cmd: 'window', book: 'Twin', command }), until);
      await window.settled();
      assert.match(other.log, /The document service bundles the template: /);
      await writeFile(join(twin, 'template/index.tsx'), code + broken);
      const said = await until('the error', async () => { const { status } = await window.tell({ cmd: 'chrome' }); return /index\.tsx/.test(status) && status; }, 60);
      assert.equal(message, said);
      await other.request({ cmd: 'quit' });
      await other.exited();
    } finally { await rename(away, helper); }
  });
}
