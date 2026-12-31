import assert from 'node:assert/strict';
import { appendFile, cp, mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// Loaded as it is: bundled into this file, it would take itself for the script that was started.
const { buildPages } = await import(pathToFileURL(resolve('mac/web/build.mjs')).href) as { buildPages(out: string, options?: { release?: boolean }): Promise<boolean> };
const hook = '__imageflowSheetTest';

test('a development and a release build at the same time each get their own pages, and build them again only for a change', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-pages-')), [development, release] = ['development', 'release'].map((name) => join(folder, name, 'editor'));
  const page = (out: string) => readFile(join(out, 'sheet-editor.js'), 'utf8');
  try {
    assert.deepEqual(await Promise.all([buildPages(development), buildPages(release, { release: true })]), [true, true]);
    for (const out of [development, release]) {
      assert.deepEqual((await readdir(out)).sort(), ['assets', 'index.html', 'presentation-bridge.js', 'sheet-editor.css', 'sheet-editor.js']);
      for (const [, asset] of (await readFile(join(out, 'index.html'), 'utf8')).matchAll(/(?:src|href)="\/([^"]+)"/g)) await stat(join(out, asset));
    }
    assert.ok((await page(development)).includes(hook));
    assert.ok(!(await page(release)).includes(hook));

    const { ino } = await stat(release);
    assert.equal(await buildPages(release, { release: true }), false);
    assert.equal((await stat(release)).ino, ino, 'nothing was built');
    // What somebody else left there, or changed, is not taken into an app.
    await appendFile(join(release, 'sheet-editor.js'), '//' + hook);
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
  for (const path of ['src', 'mac/web', 'index.html', 'vite.config.ts', 'tsconfig.json', 'package.json', 'package-lock.json']) await cp(resolve(path), join(folder, path), { recursive: true });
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
    // One of the page of the sheet, by esbuild, and one of the frames and the presentation, by Vite.
    for (const [path, mark] of [['mac/web/sheet-editor.tsx', 'changed-sheet'], ['src/main.tsx', 'changed-frames']]) {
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
    await appendFile(join(folder, 'src/main.tsx'), "\nimport { value } from '../elsewhere/value';\n(globalThis as Record<string, unknown>).testMark = value;\n");
    // Saved once, when Vite has read it and before the build ends.
    await writeFile(join(folder, 'vite.config.ts'), `import { existsSync, writeFileSync } from 'node:fs';
import react from '@vitejs/plugin-react';
const done = ${JSON.stringify(join(folder, 'saved'))};
export default { plugins: [react(), { name: 'save', closeBundle() { if (!existsSync(done)) { writeFileSync(done, ''); writeFileSync(${JSON.stringify(value)}, "export const value = 'second-value';\\n"); } } }] };
`);
    assert.equal(await build(), true);
    assert.ok((await text()).includes('first-value'), 'the first build read it before');
    assert.equal(await build(), true, 'the old output does not count as current');
    assert.ok((await text()).includes('second-value'));
    assert.equal(await build(), false);
    await writeFile(value, "export const value = 'third-value';\n");
    assert.equal(await build(), true, 'and a later change counts too');
    assert.ok((await text()).includes('third-value'));
  } finally { await rm(folder, { recursive: true, force: true }); }
});
