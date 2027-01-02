import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { appendFile, cp, mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// Loaded as it is: bundled into this file, it would take itself for the script that was started.
const { buildPages, manifestOf } = await import(pathToFileURL(resolve('mac/web/build.mjs')).href) as {
  buildPages(out: string, options?: { release?: boolean }): Promise<boolean>; manifestOf(out: string, built: Record<string, object>): Promise<Pages>; };
type Pages = { pages: Record<string, { document: string; files: string[] }> };
const pagesOf = async (out: string) => (JSON.parse(await readFile(join(out, 'pages.json'), 'utf8')) as Pages).pages;
const hook = '__imageflowSheetTest';

test('a development and a release build at the same time each get their own pages, and build them again only for a change', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-pages-')), [development, release] = ['development', 'release'].map((name) => join(folder, name, 'editor'));
  const text = async (out: string, page: string) => (await Promise.all((await pagesOf(out))[page].files.filter((name) => name.endsWith('.js')).map((name) => readFile(join(out, name), 'utf8')))).join('\n');
  const page = (out: string) => text(out, 'editor');
  try {
    assert.deepEqual(await Promise.all([buildPages(development), buildPages(release, { release: true })]), [true, true]);
    for (const out of [development, release]) {
      assert.deepEqual((await readdir(out)).sort(), ['assets', 'editor.html', 'pages.json', 'presentation.html', 'render.html']);
      const pages = await pagesOf(out);
      assert.deepEqual(Object.keys(pages), ['editor', 'presentation', 'render']);
      // All that is there is of a page, and each page has a script and a style of its own.
      assert.deepEqual([...new Set(Object.values(pages).flatMap(({ files }) => files))].sort(), (await readdir(join(out, 'assets'))).map((name) => 'assets/' + name).sort());
      for (const name of ['editor', 'render']) for (const end of ['js', 'css']) assert.ok(pages[name].files.some((file) => file.startsWith('assets/' + name + '-') && file.endsWith(end)), name + ' ' + end);
      // The code of a template runs where the page of the sheet and the way to the app are not.
      assert.ok((await page(out)).includes('__imageflowToApp') && (await text(out, 'presentation')).includes('__imageflowToApp'));
      assert.ok(!(await text(out, 'render')).includes('__imageflowToApp'));
    }
    assert.ok((await page(development)).includes(hook));
    assert.ok(!(await page(release)).includes(hook));

    const { ino } = await stat(release);
    assert.equal(await buildPages(release, { release: true }), false);
    assert.equal((await stat(release)).ino, ino, 'nothing was built');
    // What somebody else left there, or changed, is not taken into an app.
    await appendFile(join(release, (await pagesOf(release)).editor.files.find((name) => name.endsWith('.js'))!), '//' + hook);
    assert.equal(await buildPages(release, { release: true }), true);
    assert.ok(!(await page(release)).includes(hook));
    await appendFile(join(release, 'assets/App-old.js'), '');
    assert.equal(await buildPages(release, { release: true }), true);
    assert.ok(!(await readdir(join(release, 'assets'))).includes('App-old.js'));
    // The other kind in the same folder.
    assert.equal(await buildPages(release), true);
    assert.ok((await page(release)).includes(hook));
    assert.ok((await page(development)).includes(hook), 'and the other folder stays');
  } finally { await rm(folder, { recursive: true, force: true }); }
});

/** The sources in a folder of their own, with their own copy of the script, so that a test may change them. Only the packages are those of this checkout. */
async function project(folder: string) {
  for (const path of ['src', 'mac/web', 'mac/dependencies.mjs', 'tsconfig.json', 'package.json', 'package-lock.json']) await cp(resolve(path), join(folder, path), { recursive: true });
  await symlink(resolve('node_modules'), join(folder, 'node_modules'));
  const own = await import(pathToFileURL(join(folder, 'mac/web/build.mjs')).href) as { buildPages: typeof buildPages }, out = join(folder, 'out/editor');
  const text = async () => (await Promise.all((await readdir(out, { recursive: true })).filter((name) => name.endsWith('.js')).map((name) => readFile(join(out, name), 'utf8')))).join('\n');
  return { build: () => own.buildPages(out), text };
}

test('a changed source is in the next build, although nobody touched the output', async () => {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-pages-')));
  try {
    const { build, text } = await project(folder);
    assert.equal(await build(), true);
    assert.equal(await build(), false);
    for (const [path, mark] of [['mac/web/editor.tsx', 'changed-sheet'], ['mac/web/presentation.tsx', 'changed-presentation'], ['src/render.tsx', 'changed-frames']]) {
      assert.ok(!(await text()).includes(mark));
      await appendFile(join(folder, path), `\n(globalThis as Record<string, unknown>).testMark = '${mark}';\n`);
      assert.equal(await build(), true, path);
      assert.ok((await text()).includes(mark), path);
      assert.equal(await build(), false, path);
    }
  } finally { await rm(folder, { recursive: true, force: true }); }
});

test('a file elsewhere that is saved while the pages are built is looked at again', async () => {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-pages-'))), value = join(folder, 'elsewhere/value.ts');
  try {
    const { build, text } = await project(folder);
    await mkdir(join(folder, 'elsewhere'));
    await writeFile(value, "export const value = 'first-value';\n");
    await appendFile(join(folder, 'mac/web/render.ts'), "\nimport { value } from '../../elsewhere/value';\n(globalThis as Record<string, unknown>).testMark = value;\n");
    // Saved once, when Vite has read it and before the build ends.
    const config = join(folder, 'mac/web/vite.config.ts');
    await writeFile(config, `import { existsSync, writeFileSync } from 'node:fs';
const done = ${JSON.stringify(join(folder, 'saved'))};
` + (await readFile(config, 'utf8')).replace('plugins: [react()],', `plugins: [react(), { name: 'save', closeBundle() { if (!existsSync(done)) { writeFileSync(done, ''); writeFileSync(${JSON.stringify(value)}, "export const value = 'second-value';\\n"); } } }],`));
    assert.equal(await build(), true);
    assert.ok((await text()).includes('first-value'), 'the first build read it before');
    assert.equal(await build(), true, 'the old output does not count as current');
    assert.ok((await text()).includes('second-value'));
    assert.equal(await build(), false);
    await writeFile(value, "export const value = 'third-value';\n");
    assert.equal(await build(), true, 'and a later change counts too');
    assert.ok((await text()).includes('third-value'));

    // In a build of the app Xcode asks no second time, as it takes what a file is after the script for what it was made from. So the script does it itself, and says what it read.
    await writeFile(value, "export const value = 'first-value';\n");
    await rm(join(folder, 'saved'));
    const other = join(folder, 'other/editor'), list = join(folder, 'other/pages.d');
    execFileSync(process.execPath, [join(folder, 'mac/web/build.mjs'), '--out', other, '--dependencies', list]);
    const made = (await Promise.all((await readdir(join(other, 'assets'))).filter((name) => name.endsWith('.js')).map((name) => readFile(join(other, 'assets', name), 'utf8')))).join('\n');
    assert.ok(made.includes('second-value') && !made.includes('first-value'));
    const files = (await readFile(list, 'utf8')).split(' \\\n  ');
    for (const path of [value, join(folder, 'src'), join(folder, 'mac/web/render.ts'), join(folder, 'package.json')]) assert.ok(files.includes(path), path);
  } finally { await rm(folder, { recursive: true, force: true }); }
});

test('a build that lacks something, or has more than its pages load, fails and says what', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-pages-'));
  const put = async (name: string, text = '') => { await mkdir(join(folder, name, '..'), { recursive: true }); await writeFile(join(folder, name), text); };
  // `render` loads a part later, with a style that names a font.
  const built = (): Record<string, object> => ({
    'editor.html': { file: 'assets/editor-1.js', imports: ['_shared.js'] }, 'presentation.html': { file: 'assets/presentation-1.js', imports: ['_shared.js'] },
    'render.html': { file: 'assets/render-1.js', imports: ['_shared.js'], dynamicImports: ['../../src/late.ts'] }, '_shared.js': { file: 'assets/shared-1.js' },
    '../../src/late.ts': { file: 'assets/late-1.js', css: ['assets/late-1.css'], assets: ['assets/face-1.woff2'] },
  });
  try {
    for (const name of ['editor', 'presentation', 'render']) { await put(name + '.html', `<script type="module" src="/assets/${name}-1.js"></script>`); await put(`assets/${name}-1.js`); }
    for (const name of ['shared-1.js', 'late-1.js', 'face-1.woff2']) await put('assets/' + name);
    await put('assets/late-1.css', '@font-face{src:url(/assets/face-1.woff2)}i{background:url("data:image/svg+xml,%3Csvg/%3E")}');
    const { pages } = await manifestOf(folder, built());
    assert.deepEqual(pages.render, { document: 'render.html', files: ['assets/face-1.woff2', 'assets/late-1.css', 'assets/late-1.js', 'assets/render-1.js', 'assets/shared-1.js'] });
    assert.deepEqual(pages.editor.files, ['assets/editor-1.js', 'assets/shared-1.js']);

    const without = (key: string) => { const all = built(); delete all[key]; return all; };
    await assert.rejects(manifestOf(folder, without('presentation.html')), /no presentation\.html, which the page “presentation”/);
    await assert.rejects(manifestOf(folder, without('../../src/late.ts')), /no \.\.\/\.\.\/src\/late\.ts, which the page “render”/);
    await assert.rejects(manifestOf(folder, { ...built(), '../../src/late.ts': { file: 'assets/late-1.js', css: ['assets/late-1.css'] } }), /late-1\.css names \/assets\/face-1\.woff2/);
    await put('assets/left-1.js');
    await assert.rejects(manifestOf(folder, built()), /No page loads assets\/left-1\.js/);
    await rm(join(folder, 'assets/left-1.js'));
    await rm(join(folder, 'assets/face-1.woff2'));
    await assert.rejects(manifestOf(folder, built()), /no assets\/face-1\.woff2, which the page “render” loads/);
    await put('assets/face-1.woff2');
    await rm(join(folder, 'editor.html'));
    await assert.rejects(manifestOf(folder, built()), /no editor\.html/);
  } finally { await rm(folder, { recursive: true, force: true }); }
});
