import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { cp, mkdtemp, readFile, readdir, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, relative, resolve, sep } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import type { TestContext } from 'node:test';
import * as React from 'react';
import * as jsx from 'react/jsx-runtime';
import { loadProject } from '../desktop/project';
import { configureSourceStore, SourceStore } from '../desktop/source-store';
import { withDefaultCover } from '../src/default-cover';
import { bookFormatVersion, projectSchema } from '../src/project';
import { setNativeAppRuns } from '../src/newer-format';
import { applyProjectCommands } from '../src/project-commands';
import { chooseFormat, normalizeTemplate, runtime, templateInfo, templateSchema } from '../src/template';

// The compatibility books (tests/compat/README.md) keep opening with the current app without being rewritten.
// Rendering, checking and exporting them is covered by scripts/smoke-compat-books.mjs in the desktop suite.
const books = resolve('tests/compat/books');

// Every file of a book except the app's private `.imageflow/` folder, with its content hash; with `all`, that folder
// too. A folder that is not there has no files.
async function contents(folder: string, all = false) {
  const files: Record<string, string> = {};
  const walk = async (directory: string) => {
    for (const entry of await readdir(directory, { withFileTypes: true }).catch(() => [])) {
      const path = join(directory, entry.name);
      if (entry.isDirectory()) {
        if (all || path !== join(folder, '.imageflow')) await walk(path);
      } else {
        files[relative(folder, path).split(sep).join('/')] = createHash('sha256').update(await readFile(path)).digest('hex');
      }
    }
  };
  await walk(folder);
  return files;
}

async function copy(t: TestContext, name: string) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-compat-')));
  const folder = join(work, name);
  // Background digests of the photos keep writing the source registry; let them finish before removing it.
  t.after(async () => { await SourceStore.drain(); await SourceStore.release(folder); await rm(work, { recursive: true, force: true }); });
  configureSourceStore(join(work, 'source-cache'));
  await cp(join(books, name), folder, { recursive: true });
  return { folder, cache: join(work, 'cache') };
}

const names = await readdir(books);

test('there is a compatibility book for every built-in starter', async () => {
  const starters = JSON.parse(await readFile(resolve('sample/starters.json'), 'utf8')) as { folder: string }[];
  assert.deepEqual([...names].sort(), starters.map(({ folder }) => folder).sort());
  // scripts/smoke-compat-books.mjs renders and exports each of them against these expectations.
  const expected = JSON.parse(await readFile(resolve('tests/compat/expected.json'), 'utf8')) as Record<string, unknown>;
  assert.deepEqual(Object.keys(expected).sort(), [...names].sort());
});

for (const name of names) {
  test(name + ' compatibility book opens with every source and its template, and opening it changes no file', async (t) => {
    const { folder, cache } = await copy(t, name);
    const before = await contents(folder);
    const book = await loadProject(folder, cache);
    // Books without page states stay in format 1, which every released version reads; the starter's page pairs need 2.
    assert.equal(book.project.schemaVersion, book.project.spreads.some(({ split }) => split) ? 2 : 1);
    assert.deepEqual(Object.values(book.sources!).filter(({ problem }) => problem), []);
    assert.ok(book.project.spreads.length > 0);
    // Every registered source resolved.
    assert.equal(book.photos.size, Object.keys(book.photoIndex).length);
    assert.deepEqual(Object.keys(book.texts).sort(), Object.keys(book.project.texts).sort());
    assert.deepEqual(Object.entries(book.files).filter(([, file]) => file.problem), []);
    // The book's own template copy still bundles, and still has the hash the book recorded when it was made.
    assert.ok(book.assets.files.get('template.js')?.length);
    assert.deepEqual(book.assets.warnings ?? [], []);
    assert.equal(book.templateHash, book.project.template.hash);
    assert.deepEqual(await contents(folder), before);
  });
}

for (const name of names) {
  test(name + ' compatibility book: a command that does not touch the cover leaves it without one, in the format it was saved in', async (t) => {
    const { folder, cache } = await copy(t, name);
    const book = await loadProject(folder, cache);
    const saved = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
    assert.equal(Object.hasOwn(saved, 'cover'), false, 'the 1.0 compatibility books were saved without a cover');
    // The book's own template, declared as the app reads it (the render frame's load, without the page).
    Object.assign(globalThis, { ImageFlowRuntime: runtime, ImageFlowReact: React, ImageFlowJSX: jsx });
    const bundle = join(folder, '..', 'template.mjs');
    await writeFile(bundle, book.assets.files.get('template.js')!);
    const declared = templateSchema.parse(normalizeTemplate((await import(pathToFileURL(bundle).href)).default));
    const info = templateInfo(chooseFormat(declared, book.project.format));
    const result = applyProjectCommands(book, info, [{ op: 'set_title', title: 'Another title' }]);
    assert.equal(Object.hasOwn(result.files.project, 'cover'), false);
    assert.equal(result.files.project.schemaVersion, book.project.schemaVersion);
    assert.equal(projectSchema.parse(result.files.project).schemaVersion, book.project.schemaVersion);
    // A format with an exterior cover shows one all the same; the starter's has two.
    const shown = withDefaultCover(book.project, info).cover;
    assert.equal(shown !== undefined, !!info.coverFormats && Object.hasOwn(info.coverFormats, info.formatId), name);
    if (name === 'starter') assert.ok(shown, 'the starter\'s format has a cover');
    // A cover command works on it at once, and is what writes the cover.
    if (shown) {
      const same = applyProjectCommands(book, info, [{ op: 'switch_layout', cover: true, definition: shown.definition }]);
      assert.equal(Object.hasOwn(same.files.project, 'cover'), false, 'the layout it shows is no change');
      const titled = applyProjectCommands(book, info, [{ op: 'set_parameter', scope: 'cover', key: 'title', value: 'Coast' }]);
      assert.equal(titled.files.project.cover?.params.title, 'Coast');
      assert.equal(projectSchema.parse(titled.files.project).schemaVersion, 3);
    }
  });
}

test('a book saved in a newer book format says why it cannot be opened and is left unchanged (#802)', async (t) => {
  const { folder, cache } = await copy(t, names[0]);
  const file = join(folder, 'project.json');
  const project = JSON.parse(await readFile(file, 'utf8'));
  await writeFile(file, JSON.stringify({ ...project, schemaVersion: bookFormatVersion + 1, futureField: true }, null, 2) + '\n');
  // Everything in the package, its `.imageflow` folder too, and what the app keeps for the book beside it (`cache`).
  const everything = async () => ({ book: await contents(folder, true), state: await contents(cache, true) });
  const before = await everything();
  const cannot = 'This book was saved by ImageFlow 1.2 or later (book format ' + (bookFormatVersion + 1) + '), which needs macOS 15 or later on a Mac with Apple silicon. ' +
    'This Mac can no longer open it. The book was not changed.';
  const update = 'This book was saved by ImageFlow 1.2 or later (book format ' + (bookFormatVersion + 1) + '). Update ImageFlow to open it. The book was not changed.';
  // The only message: no schema path beside it. 1.1 is the last release for a Mac that cannot run 1.2, so it is not told to update.
  await assert.rejects(loadProject(folder, cache), { message: cannot });
  assert.deepEqual(await everything(), before);
  // Validation elsewhere (saves, revisions) gives the same guidance.
  const parsed = () => projectSchema.safeParse({ ...project, schemaVersion: bookFormatVersion + 1 });
  assert.equal(parsed().success, false);
  assert.equal(parsed().error!.issues[0].message, cannot);
  // A Mac with Apple silicon and macOS 15 can run 1.2: there the update is the answer, and the book is as untouched.
  setNativeAppRuns(true);
  try {
    await assert.rejects(loadProject(folder, cache), { message: update });
    assert.equal(parsed().error!.issues[0].message, update);
  } finally { setNativeAppRuns(false); }
  assert.deepEqual(await everything(), before);
  // An older or malformed version is not mistaken for a newer book.
  assert.doesNotMatch(projectSchema.safeParse({ ...project, schemaVersion: 0 }).error!.issues[0].message, /newer/);
});
