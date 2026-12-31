import assert from 'node:assert/strict';
import { appendFile, mkdtemp, readdir, readFile, rm, stat } from 'node:fs/promises';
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
