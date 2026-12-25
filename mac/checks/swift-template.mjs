// The part of swift-document.mjs about the template: Swift compiles it, once for each state of it, and everything that draws a sheet draws from that.
// The document service's own esbuild is a script that only notes that it was started. So what the window, the previews, the Book check and the export show here
// can only come from the bundle that Swift made. The types are checked by the TypeScript in the app; the service has no checker.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { chmod, cp, mkdir, readFile, readdir, rename, rm, stat, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import sharp from 'sharp';
import { windowOf } from './swift-document-edits.mjs';

/** An `npm` that brings the starter's packages out of its own saved bundle, and one more: no check asks the registry. */
async function fakeNpm(folder, starter) {
  const [registry, bin, asked] = [join(folder, 'registry'), join(folder, 'bin'), join(folder, 'asked')], vendor = join(starter, 'vendor');
  const manifest = JSON.parse(await readFile(join(vendor, 'manifest.json'), 'utf8'));
  const linked = Object.entries(JSON.parse(await readFile(join(starter, 'package.json'), 'utf8')).dependencies).filter(([, spec]) => spec.startsWith('file:')).map(([name]) => name);
  await cp(join(vendor, 'types/packages'), registry, { recursive: true });
  await cp(join(vendor, 'modules'), join(registry, '.saved'), { recursive: true });
  for (const name of linked) await rm(join(registry, name), { recursive: true, force: true });
  for (const [name, version] of Object.entries(manifest.packages)) {
    const { js, exports } = manifest.modules[name], from = JSON.stringify('../.saved/' + js.slice('modules/'.length));
    await mkdir(join(registry, name), { recursive: true });
    await writeFile(join(registry, name, 'saved.js'), `export * from ${from};\n` + (exports.includes('default') ? `export { default } from ${from};\n` : ''));
    await writeFile(join(registry, name, 'package.json'), JSON.stringify({ name, version, type: 'module', main: 'saved.js', types: manifest.types[name].split('/packages/' + name + '/')[1] }));
  }
  for (const [name, { css }] of Object.entries(manifest.modules)) if (css) await cp(join(vendor, css), join(registry, name));
  await mkdir(join(registry, 'blue-paper'));
  await writeFile(join(registry, 'blue-paper/package.json'), JSON.stringify({ name: 'blue-paper', version: '1.0.0' }));
  await writeFile(join(registry, 'blue-paper/paper.css'), '.field-book .paper { background: #0000ff !important; }\n');
  await mkdir(bin);
  const script = (after) => writeFile(join(bin, 'npm'), `#!/bin/sh\necho "$@" >> '${asked}'\n${after}\n`).then(() => chmod(join(bin, 'npm'), 0o755));
  return { bin, linked, asked: async () => (await readFile(asked, 'utf8').catch(() => '')).split('\n').filter(Boolean),
    /** Links the packages that are folders of the template, as npm does. */
    installs: (template) => script(`cp -R '${registry}' node_modules` + linked.map(name => ` && ln -s '${join(template, 'packages', name)}' 'node_modules/${name}'`).join('')),
    fails: () => script("echo 'npm error code E404' >&2\nexit 1") };
}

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

  const npm = await fakeNpm(join(work, 'npm'), 'sample/starter/template');
  const app = launch({ ESBUILD_BINARY_PATH: fake, IMAGEFLOW_PREVIEW_CACHE: cache, PATH: npm.bin + ':/usr/bin:/bin' });
  const [folder, twin] = [await copyOf('Templates'), await copyOf('Twin')];
  const styles = join(folder, 'template/styles.css'), index = join(folder, 'template/index.tsx');
  const [style, code] = [await readFile(styles, 'utf8'), await readFile(index, 'utf8')];
  const paper = /--paper: (#[0-9a-f]{6});/.exec(style)?.[1], green = style.replace('--paper: ' + paper + ';', '--paper: #00ff00;');
  assert.notEqual(green, style, 'the starter names the colour of its paper');

  const of = book => {
    const window = windowOf(command => app.request({ cmd: 'window', book, command }), until);
    return Object.assign(window, {
      counts: async () => { const { compiled, reused } = await app.request({ cmd: 'editing', book }); return [compiled, reused]; },
      /** How many pages were opened to read what the template declares. */
      declared: async () => (await app.request({ cmd: 'editing', book })).declared,
      /** What the app answers to an edit of a document parameter that its page asks for. */
      edit: async (key, value) => {
        const { revision } = await app.request({ cmd: 'editing', book }), operations = JSON.stringify([{ op: 'set_parameter', scope: 'document', key, value }]);
        return window.evaluate(`window.__imageflowChannel.request('requestEdit', ${JSON.stringify({ operationId: randomUUID(), basedOn: revision, operations })}).then(one => JSON.stringify(one))`);
      },
      /** How often the types were checked, and how often what was found before was taken. */
      types: async () => (await app.request({ cmd: 'editing', book })).types,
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
  await check('template: a type error is in the Book check as the Node type check words it, and goes when it is mended', async () => {
    const isOfTypes = one => one.code.startsWith('typescript-');
    assert.deepEqual((await report()).findings.filter(isOfTypes), []);
    const [before] = await window.types();
    await writeFile(index, code + "\nexport const wrong: number = 'x';\n");
    await until('the template is compiled', async () => (await window.counts())[0] === 4, 30);
    await window.settled();
    const { state, findings } = await report();
    // Without the flag no Book check asks for types. This is what the Electron app's agent tool answers of the same book.
    execFileSync(process.execPath, ['mac/Tests/TemplateCompilerTests/service-types.mjs', join(work, 'types'), folder]);
    const { diagnostics } = JSON.parse(await readFile(join(work, 'types/0.json'), 'utf8'));
    assert.equal(diagnostics.length, 1);
    assert.equal(state, 'ready', 'the book is drawn all the same');
    assert.deepEqual(findings.filter(isOfTypes).map(({ code, severity, message, file }) => ({ code, severity, message, file })),
      diagnostics.map(({ code, severity, message, location }) => ({ code, severity, message, file: [location.path, location.line, location.column].join(':') })));
    assert.deepEqual((await report()).findings.filter(isOfTypes).length, 1);
    assert.equal((await window.types())[0], before + 1, 'checked once for this state of the template');
    await writeFile(index, code);
    await until('the template of before', async () => (await window.counts())[1] === 3, 30);
    await window.settled();
    assert.deepEqual((await report()).findings.filter(isOfTypes), []);
    const [checked, reused] = await window.types();
    assert.deepEqual([checked, reused > 0], [before + 1, true], 'a template checked before is not checked again');
    assert.doesNotMatch(await readFile('mac/service/backend.generated.mjs', 'utf8'), /typecheck-worker/, 'the service has no type checker');
  });
  const rebuild = 'rebuildTemplateDependencies:';
  const offered = async () => (await app.request({ cmd: 'validate', book: 'Templates', actions: [rebuild] })).offers[rebuild].enabled;
  const loads = async () => (await app.request({ cmd: 'editing', book: 'Templates' })).loads;
  await check('template: packages that npm cannot install are said, and the book stays as it is', async () => {
    assert.ok((await app.state()).menus.includes('Book'));
    await npm.fails();
    const [before, manifest] = [await window.counts(), await readFile(join(folder, 'template/vendor/manifest.json'), 'utf8')];
    assert.equal((await app.request({ cmd: 'action', book: 'Templates', action: rebuild })).done, true);
    const sheet = await app.sheet('Templates', 30);
    assert.ok(sheet.texts.some(text => text === 'npm install failed (exit 1):\nnpm error code E404'), JSON.stringify(sheet));
    await app.press('Templates', 'OK');
    await until('the command is offered again', offered);
    assert.deepEqual([await window.counts(), await readFile(join(folder, 'template/vendor/manifest.json'), 'utf8')], [before, manifest]);
  });
  await check('template: Rebuild Template Dependencies runs the npm of the user once, and the page loads the new packages once', async () => {
    await npm.installs(join(folder, 'template'));
    // The template cannot be compiled until its new package is there.
    await writeFile(index, code + "\nimport 'blue-paper/paper.css';\n");
    await until('the missing package is said', async () => /blue-paper\/paper\.css, which is not in its saved dependency bundle/.test(await window.status()), 30);
    // Somebody ran npm in the template.
    await mkdir(join(folder, 'template/node_modules'));
    const [compiled] = await window.counts(), before = await loads();
    assert.equal((await app.request({ cmd: 'action', book: 'Templates', action: rebuild })).done, true);
    assert.equal(await offered(), false, 'not twice at once');
    const said = await until('the result', async () => { const now = await window.status(); return /^Rebuilt/.test(now) && now; }, 60);
    assert.equal(said, 'Rebuilt the template’s dependencies: 5 imports bundled into template/vendor.');
    await until('the sheets on blue paper', async () => await window.paper() === '#0000ff', 60);
    await window.settled();
    assert.deepEqual([(await window.counts())[0], await loads()], [compiled + 1, before + 1], 'compiled once, loaded once');
    assert.deepEqual(await npm.asked(), Array(2).fill('install --ignore-scripts --no-audit --no-fund --loglevel=error'));
    assert.deepEqual((await app.sheet('Templates')).buttons, ['Move to Trash', 'Keep']);
    await app.press('Templates', 'Keep');
    await until('no sheet', async () => (await app.document('Templates')).sheets.length === 0);
    assert.ok(await stat(join(folder, 'template/node_modules')));
    await rm(join(folder, 'template/node_modules'), { recursive: true });
    assert.deepEqual((await readdir(join(folder, 'template'))).filter(name => name.startsWith('.vendor')), []);
    assert.deepEqual((await report()).findings.filter(one => one.severity === 'error' && /^(template|typescript)-/.test(one.code)), []);
  });
  await check('template: the same packages again are bundled without npm, and the page is left alone', async () => {
    const before = [await window.counts(), await loads()];
    await app.request({ cmd: 'action', book: 'Templates', action: rebuild });
    await until('done', offered, 60);
    assert.match(await window.status(), /^Rebuilt/);
    assert.deepEqual([[await window.counts(), await loads()], (await npm.asked()).length], [before, 2]);
  });
  const parameters = 'const documentParameters = {', probe = parameters + "\n  probe: p.string({ label: 'Probe', default: '' }),";
  let now;
  await check('template: a parameter that a template file adds can be set, and no edit of the book reads the template again', async () => {
    now = await readFile(index, 'utf8');
    const [before, loaded] = [await window.declared(), await loads()];
    assert.equal((await window.edit('probe', 'x')).outcome, 'refused');
    await writeFile(index, now.replace(parameters, probe));
    await until('the new parameter is accepted', async () => (await window.edit('probe', 'x')).outcome === 'applied', 30);
    assert.equal((await window.edit('probe', 'y')).outcome, 'applied');
    // The parameter is there before the service has read the template, which waits for what it declares.
    await until('the template read by the service', async () => await loads() > loaded, 30);
    let sheet, since;
    await until('the live sheet drawn from it', async () => {
      const drawn = await window.drawn();
      if (!drawn || drawn !== sheet) [sheet, since] = [drawn, Date.now()];
      return drawn && Date.now() - since > 1500;
    }, 30);
    await window.settled();
    assert.equal(await window.declared(), before + 1, 'read once for this state of the template');
  });
  await check('template: declarations that are not valid are said, the Book check lists them, and edits are judged by those before', async () => {
    const before = await until('the live sheet', window.drawn, 30), version = /\n  version: '[^']*',/.exec(now)[0];
    await writeFile(index, now.replace(parameters, probe).replace(version, "\n  version: '',"));
    const said = await until('the error', async () => { const status = await window.status(); return /version/.test(status) && status; }, 30);
    assert.match(said, /Template → version: /);
    // For a moment the page says that it is not ready, while the message appears.
    assert.equal(await until('the live sheet', window.drawn, 5), before, 'the sheet of before is still there');
    assert.equal((await window.edit('probe', 'z')).outcome, 'applied');
    const { state, findings } = await report();
    assert.equal(state, 'error');
    assert.deepEqual(findings.filter(one => one.code.startsWith('template-')).map(one => [one.code, one.severity]), [['template-declaration-invalid', 'error']], JSON.stringify(findings));
    // One that throws when it is loaded.
    await writeFile(index, now.replace(parameters, "throw new Error('no such map');\n" + probe));
    await until('the other error', async () => /no such map/.test(await window.status()), 30);
    assert.deepEqual((await report()).findings.map(one => one.code), ['template-load-failed']);
    await writeFile(index, now);
    await until('the message is gone', async () => await window.status() === 'Loaded the book as it changed on disk.', 60);
    await until('the parameter is gone', async () => (await window.edit('probe', 'x')).outcome === 'refused', 30);
    assert.deepEqual((await report()).findings.filter(one => one.severity === 'error' && one.code.startsWith('template-')), []);
  });
  await check('template: another book with the same template compiles nothing', async () => {
    await app.open(twin);
    await app.page('Twin');
    await of('Twin').settled();
    assert.deepEqual(await of('Twin').counts(), [0, 1]);
    assert.equal(await serviceCompiled(), '', 'the service bundled no template');
    assert.doesNotMatch(app.log, /The document service bundles the template/);
  });
  await check('template: one that never ends loading holds up neither an edit nor quitting', async () => {
    const file = join(twin, 'template/index.tsx'), other = of('Twin'), before = await other.declared();
    await writeFile(file, code.replace(parameters, 'for (;;) {}\n' + parameters));
    await until('the page that loads it', async () => await other.declared() === before + 1, 30);
    assert.equal((await other.edit('textSize', 11)).outcome, 'applied');
    await app.saved('Twin');
    const from = Date.now();
    await app.request({ cmd: 'quit' });
    await app.exited();
    assert.ok(Date.now() - from < 10_000, `the app took ${Date.now() - from} ms to end`);
    await writeFile(file, code);
  });

  await check('template: without its helper the document service bundles the template, says so, and has the same words for an error', async () => {
    const checker = join(dirname(helper), 'tsc'), away = helper + '.away', other = launch({ IMAGEFLOW_PREVIEW_CACHE: join(work, 'no-helper-cache') });
    await rename(helper, away);
    await rename(checker, checker + '.away');
    try {
      await other.start(twin);
      await other.page('Twin');
      const window = windowOf(command => other.request({ cmd: 'window', book: 'Twin', command }), until);
      await window.settled();
      assert.match(other.log, /The document service bundles the template: /);
      const { findings } = await until('the Book check', async () => { const now = await window.tell({ cmd: 'check', op: 'state' }); return now.ready && !now.checking && now; }, 120);
      assert.deepEqual(findings.filter(one => one.code.startsWith('typescript-')), []);
      assert.match(other.log, /The Book check leaves out the template's types: /);
      await writeFile(join(twin, 'template/index.tsx'), code + broken);
      const said = await until('the error', async () => { const { status } = await window.tell({ cmd: 'chrome' }); return /index\.tsx/.test(status) && status; }, 60);
      assert.equal(message, said);
      await other.request({ cmd: 'quit' });
      await other.exited();
    } finally { await rename(away, helper); await rename(checker + '.away', checker); }
  });
}
