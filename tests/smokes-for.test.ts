import assert from 'node:assert/strict';
import { readdir, readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// Imported by URL so that the script's command line part does not run.
const { smokesFor, areas, bySpeed, prList } = await import(pathToFileURL(resolve('scripts', 'smokes-for.mjs')).href) as {
  smokesFor(files: string[], options?: { limit?: number }): { run: string[]; dropped: string[] };
  areas: { path: RegExp; smokes: string[] }[];
  bySpeed: string[];
  prList: string[];
};
const smokes = (names: string) => names.split(' ').map((name) => 'smoke-' + name).sort();

test('every smoke is known, and every name in the tables is a smoke', async () => {
  const scripts = (await readdir('scripts')).flatMap((name) => /^smoke-(.+)\.mjs$/.exec(name)?.[1] ?? []).sort();
  assert.deepEqual([...bySpeed].sort(), scripts, 'add a new smoke to bySpeed, and to the areas it drives');
  for (const { path, smokes } of areas) for (const name of smokes) assert.ok(scripts.includes(name), name + ' in ' + path);
  assert.ok(prList.length > 0 && prList.every((name) => scripts.includes(name)));
});

test('every source rule matches a file of the repository', async () => {
  const roots = ['src', 'desktop', 'scripts', 'docs/template-api', 'sample', 'tests/fixtures', 'tests/compat'];
  const files = (await Promise.all(roots.map(async (root) => (await readdir(root, { recursive: true, withFileTypes: true }))
    .filter((entry) => entry.isFile()).map((entry) => (entry.parentPath + '/' + entry.name).replaceAll('\\', '/'))))).flat();
  for (const { path } of areas) assert.ok(files.some((file) => path.test(file)), 'no file matches ' + path);
});

test('a source file runs the smokes of its area', () => {
  assert.deepEqual(smokesFor(['src/EditBar.tsx']).run.sort(), smokes('photo-captions inline-text inline-editors cover'));
  assert.deepEqual(smokesFor(['src/layouts.ts']).run.sort(), smokes('layouts mcp-picker fallback-controls page-layouts facing-page'));
  assert.ok(smokesFor(['desktop/sync-pull.ts']).run.every((name) => /sync|library/.test(name)));
  assert.ok(smokesFor(['src/SyncStatus.tsx']).run.includes('smoke-sync'));
});

test('a changed smoke runs itself, whatever the limit', () => {
  assert.deepEqual(smokesFor(['scripts/smoke-proof.mjs']), { run: ['smoke-proof'], dropped: [] });
  const all = bySpeed.map((name) => 'scripts/smoke-' + name + '.mjs');
  assert.equal(smokesFor(all, { limit: 3 }).run.length, bySpeed.length);
});

test('shared and unknown files run the pull request list, never nothing', () => {
  const list = prList.map((name) => 'smoke-' + name).sort();
  for (const file of ['scripts/ui-actions.mjs', 'scripts/run-smokes.mjs', 'src/App.tsx', 'package.json', 'new/kind.of']) {
    // With the default limit: the pull request list is never cut short.
    const { run, dropped } = smokesFor([file]);
    assert.deepEqual([...run].sort(), list, file);
    assert.deepEqual(dropped, [], file);
  }
});

test('files no smoke reads run none', async () => {
  assert.deepEqual(smokesFor(['README.md', 'site/index.html', 'tests/layouts.test.ts']), { run: [], dropped: [] });
  assert.ok(JSON.parse(await readFile('package.json', 'utf8')).scripts['test:desktop:smoke'].includes('run-smokes.mjs'));
});

test('the limit takes from each area in turn and says what it left out', () => {
  const { run, dropped } = smokesFor(['desktop/sync-pull.ts', 'src/EditBar.tsx', 'src/App.tsx'], { limit: 3 });
  // src/App.tsx has no rule, so the whole pull request list runs; the limit counts what the areas add to it.
  const added = run.filter((name) => !prList.includes(name.slice('smoke-'.length)));
  assert.equal(run.length - added.length, prList.length);
  assert.equal(added.length, 3);
  assert.equal(added.filter((name) => /sync|library/.test(name)).length >= 1, true, String(added));
  assert.equal(run.filter((name) => smokes('photo-captions inline-text inline-editors cover').includes(name)).length >= 1, true, String(run));
  assert.ok(dropped.length > 0 && dropped.every((name) => !run.includes(name)));
});
