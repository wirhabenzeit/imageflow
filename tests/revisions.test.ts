import assert from 'node:assert/strict';
import fs, { cp, mkdir, mkdtemp, readFile, realpath, rm, stat, symlink, utimes, writeFile } from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { mock, test } from 'node:test';
import type { TestContext } from 'node:test';
import sharp from 'sharp';
import { photoDetails, photoFile } from '../desktop/photos';
import { computeBookStateRevision } from '../src/book-revision';
import { captureBookStateRevision, captureProjectInputs, captureProjectRevision, ProjectInputIndex, ProjectRevisionError, quietReloadPath } from '../desktop/revisions';

const project = {
  schemaVersion: 1,
  title: 'Revision test',
  template: { id: 'sample', version: '1.0.0' },
  spreads: [{ id: 'cover', definition: 'cover' }],
  texts: { note: 'texts/note.md' },
  files: { route: 'files/route.gpx' },
};
const photos = { image: { path: 'photos/image.jpg' } };
const css = 'body { color: red }';
const newCss = 'body { color: tan }';

async function makeProject(t: TestContext) {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-revision-')));
  t.after(() => rm(folder, { recursive: true, force: true }));
  for (const name of ['template', 'texts', 'photos', 'files']) await mkdir(join(folder, name));
  for (const [name, bytes] of Object.entries({
    'project.json': JSON.stringify(project), 'photos.json': JSON.stringify(photos),
    'template/index.tsx': "import './styles.css';", 'template/styles.css': css,
    'texts/note.md': '# Note', 'files/route.gpx': '<gpx/>', 'photos/image.jpg': 'photo bytes',
  })) await writeFile(join(folder, name), bytes);
  return folder;
}

async function replacePreservingTime(path: string, before: Buffer | string, after: Buffer | string) {
  const timestamp = new Date('2024-02-20T00:00:00.000Z');
  await writeFile(path, before);
  await utimes(path, timestamp, timestamp);
  const previous = await stat(path);
  await writeFile(path, after);
  await utimes(path, timestamp, timestamp);
  const next = await stat(path);
  assert.equal(next.ino, previous.ino);
  assert.equal(next.size, previous.size);
  assert.equal(next.mtimeMs, previous.mtimeMs);
}

test('a project revision is deterministic across copies and ignores temporary, cache, and unregistered files', async (t) => {
  const folder = await makeProject(t);
  const { revision, observation } = await captureProjectInputs(folder);
  assert.match(revision, /^[a-f0-9]{64}$/);
  const copy = join(folder, 'copy');
  await mkdir(copy);
  for (const name of ['files', 'photos', 'template', 'texts', 'photos.json', 'project.json']) {
    await cp(join(folder, name), join(copy, name), { recursive: true });
  }
  const copied = await captureProjectInputs(copy);
  assert.equal(copied.revision, revision);
  assert.notEqual(copied.observation, observation);

  await mkdir(join(folder, '.imageflow'));
  await writeFile(join(folder, '.imageflow', 'thumbnail.png'), 'cache');
  await mkdir(join(folder, 'template', '.imageflow-sdk'));
  await writeFile(join(folder, 'template', '.imageflow-sdk', 'imageflow.d.ts'), 'generated snapshot');
  await writeFile(join(folder, 'template', '.DS_Store'), 'macOS metadata');
  await writeFile(join(folder, 'template', 'styles.css.swp'), 'editor swap');
  await writeFile(join(folder, 'template', 'styles.css.tmp'), 'editor temporary');
  await writeFile(join(folder, 'photos', 'unused.jpg'), 'unregistered original');
  assert.equal(await captureProjectRevision(folder), revision);
});

test('revision changes with TSX, CSS, manifests, and registered source contents', async (t) => {
  const folder = await makeProject(t);
  let revision = await captureProjectRevision(folder);
  for (const [path, contents] of Object.entries({
    'template/index.tsx': "import './styles.css';\nexport default undefined;",
    'project.json': JSON.stringify({ ...project, title: 'A new title' }),
    'photos.json': JSON.stringify({ image: { ...photos.image, caption: 'A new caption' } }),
    'texts/note.md': '# Another note',
    'files/route.gpx': '<gpx><trk/></gpx>',
  })) {
    await writeFile(join(folder, path), contents);
    const changed = await captureProjectRevision(folder);
    assert.notEqual(changed, revision, path);
    revision = changed;
  }
  await replacePreservingTime(join(folder, 'template/styles.css'), css, newCss);
  const changedCss = await captureProjectRevision(folder);
  assert.notEqual(changedCss, revision);
  await replacePreservingTime(join(folder, 'photos/image.jpg'), 'photo bytes', 'other bytes');
  assert.notEqual(await captureProjectRevision(folder), changedCss);
});

test('a reverted edit restores the content revision and changes the local observation', async (t) => {
  const folder = await makeProject(t);
  const path = join(folder, 'template/styles.css');
  const timestamp = new Date('2024-02-20T00:00:00.000Z');
  await utimes(path, timestamp, timestamp);
  const initial = await captureProjectInputs(folder);
  await replacePreservingTime(path, newCss, css);
  const reverted = await captureProjectInputs(folder);
  assert.equal(reverted.revision, initial.revision);
  assert.notEqual(reverted.observation, initial.observation);
});

test('missing registered sources have a distinct revision and missing manifests fail', async (t) => {
  const folder = await makeProject(t);
  const revision = await captureProjectRevision(folder);
  await rm(join(folder, 'texts/note.md'));
  const missing = await captureProjectRevision(folder);
  assert.notEqual(missing, revision);
  assert.equal(await captureProjectRevision(folder), missing);
  await writeFile(join(folder, 'texts/note.md'), '# Note');
  assert.equal(await captureProjectRevision(folder), revision);

  const index = join(folder, 'photos.json');
  await writeFile(index, '{');
  assert.notEqual(await captureProjectRevision(folder), revision);
  await rm(index);
  await assert.rejects(captureProjectRevision(folder), { code: 'source-missing', path: 'photos.json' });
});

test('revision capture rejects absolute paths, traversal, and symlinks outside the source folder', async (t) => {
  const folder = await makeProject(t);
  for (const path of ['texts/../photos/image.jpg', join(folder, 'texts/note.md')]) {
    await writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, texts: { note: path } }));
    await assert.rejects(captureProjectRevision(folder), { code: 'source-outside-project', path });
  }
  await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  await symlink('../photos/image.jpg', join(folder, 'template/escaped.jpg'));
  await assert.rejects(captureProjectRevision(folder), { code: 'source-outside-project', path: 'template/escaped.jpg' });
});

test('contained template and source aliases track their targets', async (t) => {
  const folder = await makeProject(t);
  await mkdir(join(folder, 'template/components'));
  await writeFile(join(folder, 'template/components/layout.tsx'), 'export const label = "First";');
  await symlink('components', join(folder, 'template/alias'));
  await symlink('note.md', join(folder, 'texts/alias.md'));
  await writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, texts: { note: 'texts/alias.md' } }));
  const initial = await captureProjectRevision(folder);
  await writeFile(join(folder, 'template/components/layout.tsx'), 'export const label = "Second";');
  const changedTemplate = await captureProjectRevision(folder);
  assert.notEqual(changedTemplate, initial);
  await writeFile(join(folder, 'texts/note.md'), '# Another note');
  assert.notEqual(await captureProjectRevision(folder), changedTemplate);
});

test('capture retries a detected change and rejects inputs that keep changing', async (t) => {
  const folder = await makeProject(t);
  const path = join(folder, 'template/styles.css');
  const open = fs.open;
  let mutations = 1;
  let reads = 0;
  const patchedOpen = mock.method(fs, 'open', async (...args: Parameters<typeof open>) => {
    const handle = await open(...args);
    if (args[0] === path) {
      reads++;
      if (mutations) {
        mutations--;
        await writeFile(path, reads % 2 ? newCss + ' ' : css);
      }
    }
    return handle;
  });
  syncBuiltinESMExports();
  try {
    const recovered = await captureProjectRevision(folder);
    assert.equal(reads, 2);
    assert.equal(recovered, await captureProjectRevision(folder));

    reads = 0;
    mutations = 2;
    // Start the next run from a different size so both mutations change the open input.
    await writeFile(path, css);
    await assert.rejects(captureProjectRevision(folder), (error) =>
      error instanceof ProjectRevisionError && error.code === 'source-changed' && error.path === 'template/styles.css');
    assert.equal(reads, 2);
  } finally {
    patchedOpen.mock.restore();
    syncBuiltinESMExports();
  }
});

test('a file added after directory discovery invalidates the in-progress capture', async (t) => {
  const folder = await makeProject(t);
  const open = fs.open;
  const patchedOpen = mock.method(fs, 'open', async (...args: Parameters<typeof open>) => {
    const handle = await open(...args);
    if (args[0] === join(folder, 'template/styles.css')) {
      await writeFile(join(folder, 'template/added.tsx'), 'export const label = "Added";');
    }
    return handle;
  });
  syncBuiltinESMExports();
  try {
    await assert.rejects(captureProjectRevision(folder, { attempts: 1 }), { code: 'source-changed', path: 'template' });
  } finally {
    patchedOpen.mock.restore();
    syncBuiltinESMExports();
  }
});

test('capture respects cancellation', async (t) => {
  const folder = await makeProject(t);
  await assert.rejects(captureProjectRevision(folder, { signal: AbortSignal.abort() }), { name: 'AbortError' });
});

test('a capture cancelled as it opens a file only rejects', async (t) => {
  const folder = await makeProject(t), cancel = new AbortController(), unhandled: unknown[] = [];
  const open = fs.open;
  const patchedOpen = mock.method(fs, 'open', async (...args: Parameters<typeof open>) => {
    const handle = await open(...args);
    if (args[0] === join(folder, 'template/styles.css')) cancel.abort();
    return handle;
  });
  // In place of the test runner's own listener, which would name the file instead of what went wrong.
  const others = process.listeners('uncaughtException');
  process.removeAllListeners('uncaughtException').on('uncaughtException', (error) => { unhandled.push(error); });
  syncBuiltinESMExports();
  try {
    await assert.rejects(captureProjectRevision(folder, { signal: cancel.signal }), { name: 'AbortError' });
    await new Promise((resolve) => setTimeout(resolve, 20));
  } finally {
    patchedOpen.mock.restore();
    syncBuiltinESMExports();
    process.removeAllListeners('uncaughtException');
    for (const other of others) process.on('uncaughtException', other);
  }
  assert.deepEqual(unhandled, [], 'an error outside the capture ends the document service');
});

test('an in-place photo edit with restored mtime uses a fresh thumbnail', async (t) => {
  const folder = await makeProject(t);
  const original = join(folder, 'photos/image.png');
  const cache = join(folder, '.imageflow/photos');
  const png = (background: string) => sharp({ create: { width: 8, height: 8, channels: 3, background } })
    .png({ compressionLevel: 0 }).toBuffer();
  const [red, blue] = await Promise.all([png('#ff0000'), png('#0000ff')]);
  const timestamp = new Date('2024-02-20T00:00:00.000Z');
  await writeFile(original, red);
  await utimes(original, timestamp, timestamp);
  const before = await photoDetails(original);
  const beforeThumb = await photoFile({ ...before, original, cache }, 'thumb');

  await replacePreservingTime(original, red, blue);
  const after = await photoDetails(original);
  const afterThumb = await photoFile({ ...after, original, cache }, 'thumb');
  assert.notEqual(afterThumb, beforeThumb);
  assert.notDeepEqual(await readFile(afterThumb), await readFile(beforeThumb));
});

test('warm captures and title/template edits read no unchanged photo bytes', async (t) => {
  const folder = await makeProject(t);
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const first = await index.capture();
  assert.equal(first.revision, await captureProjectRevision(folder));
  const initial = index.metrics;
  assert.equal(initial.photoBytesHashed, Buffer.byteLength('photo bytes'));
  assert.deepEqual(await index.capture(), first);
  await writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, title: 'Edited title' }));
  index.invalidate('project.json');
  await index.capture();
  await writeFile(join(folder, 'template/styles.css'), newCss);
  index.invalidate('template/styles.css');
  const edited = await index.capture();
  assert.notEqual(edited.revision, first.revision);
  assert.equal(index.metrics.photoBytesHashed, initial.photoBytesHashed);
  assert.ok(index.metrics.cacheHits > 0);
});

test('an index names the inputs that differ between two revisions it captured lately (27 Nov)', async (t) => {
  const folder = await makeProject(t);
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const first = await index.capture();
  await writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, title: 'Edited title' }));
  index.invalidate('project.json');
  await writeFile(join(folder, 'template/styles.css'), newCss);
  index.invalidate('template/styles.css');
  const edited = await index.capture();
  assert.deepEqual(index.changedBetween(first.revision, edited.revision), ['project.json', 'template/styles.css']);
  assert.deepEqual(index.changedBetween(edited.revision, edited.revision), []);
  assert.equal(index.changedBetween('0'.repeat(64), edited.revision), undefined, 'a revision it never captured');
});

test('metadata reconciliation catches an unwatched equal-size photo edit with restored mtime', async (t) => {
  const folder = await makeProject(t);
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const path = join(folder, 'photos/image.jpg');
  const timestamp = new Date('2024-02-20T00:00:00.000Z');
  await utimes(path, timestamp, timestamp);
  const before = await index.capture();
  await replacePreservingTime(path, 'photo bytes', 'other bytes');
  const after = await index.capture();
  assert.notEqual(before.revision, after.revision);
  assert.notEqual(before.observation, after.observation);
  assert.equal(index.metrics.photoFilesHashed, 2);
  await index.capture();
  assert.equal(index.metrics.photoFilesHashed, 2);
});

test('cached inputs still reject escaped symlinks and discover new template files without events', async (t) => {
  const folder = await makeProject(t);
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const before = await index.capture();
  await writeFile(join(folder, 'template/added.ts'), 'export const heading = "New";');
  assert.notEqual((await index.capture()).revision, before.revision);
  await rm(join(folder, 'photos/image.jpg'));
  await symlink('../texts/note.md', join(folder, 'photos/image.jpg'));
  await assert.rejects(index.capture(), { code: 'source-outside-project', path: 'photos/image.jpg' });
  assert.equal(index.metrics.photoFilesHashed, 1);
});

test('watcher invalidation rejects a running capture even if file contents did not change', async (t) => {
  const folder = await makeProject(t);
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const initial = await index.capture();
  const open = fs.open;
  const patchedOpen = mock.method(fs, 'open', async (...args: Parameters<typeof open>) => {
    const handle = await open(...args);
    if (args[0] === join(folder, 'project.json')) index.invalidate('template/styles.css');
    return handle;
  });
  syncBuiltinESMExports();
  try { await assert.rejects(index.capture({ attempts: 1 }), { code: 'source-changed' }); }
  finally { patchedOpen.mock.restore(); syncBuiltinESMExports(); }
  const after = await index.capture();
  assert.equal(after.revision, initial.revision);
  assert.notEqual(after.observation, initial.observation);
  assert.equal(index.metrics.photoFilesHashed, 1);
});

test('unknown watcher events clear cached digests and concurrent checks share one cold scan', async (t) => {
  const folder = await makeProject(t);
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const [one, two] = await Promise.all([index.capture(), index.capture()]);
  assert.deepEqual(one, two);
  assert.equal(index.metrics.photoFilesHashed, 1);
  index.invalidate();
  const reconciled = await index.capture();
  assert.equal(reconciled.revision, one.revision);
  assert.notEqual(reconciled.observation, one.observation);
  assert.equal(index.metrics.photoFilesHashed, 2);
});

test('removed sources are evicted and retired sessions cannot reuse their index', async (t) => {
  const folder = await makeProject(t);
  const index = new ProjectInputIndex(folder);
  await index.capture();
  await writeFile(join(folder, 'photos.json'), '{}');
  await index.capture();
  await writeFile(join(folder, 'photos.json'), JSON.stringify(photos));
  await index.capture();
  assert.equal(index.metrics.photoFilesHashed, 2);
  await assert.rejects(index.capture({ signal: AbortSignal.abort() }), { name: 'AbortError' });
  index.close();
  await assert.rejects(index.capture(), { code: 'source-changed' });
});

test('the portable book-state revision is the same for linked photos and texts on another Mac or with missing originals', async (t) => {
  const alice = await makeProject(t), bob = await makeProject(t), bare = await makeProject(t);
  const linked = (home: string) => ({
    project: JSON.stringify({ ...project, texts: { note: { path: home + '/note.md', linked: true } }, files: { route: { path: home + '/route.gpx', linked: true } } }),
    photos: JSON.stringify({ image: { path: home + '/photo.jpg', linked: true, caption: 'Sunrise' } }),
  });
  for (const [folder, home] of [[alice, '/Users/alice/Pictures'], [bob, '/Users/bob/Library/Mobile Documents'], [bare, '/Volumes/Gone']] as const) {
    await writeFile(join(folder, 'project.json'), linked(home).project);
    await writeFile(join(folder, 'photos.json'), linked(home).photos);
  }
  const revision = await captureBookStateRevision(alice);
  assert.match(revision, /^[a-f0-9]{64}$/);
  assert.equal(await captureBookStateRevision(bob), revision);
  assert.equal(await captureBookStateRevision(bare), revision);
  // Linked stays part of the state: the same photo copied into the book is another book state.
  await writeFile(join(bob, 'photos.json'), JSON.stringify({ image: { path: 'photos/photo.jpg', caption: 'Sunrise' } }));
  assert.notEqual(await captureBookStateRevision(bob), revision);
});

test('the portable book-state revision follows user-authored state and ignores originals, derived facts and temporary files', async (t) => {
  const folder = await makeProject(t);
  const revision = await captureBookStateRevision(folder);
  await writeFile(join(folder, 'photos', 'image.jpg'), 'replaced photo bytes');
  await writeFile(join(folder, 'assets-meta.json'), JSON.stringify({ version: 1, assets: {} }));
  await writeFile(join(folder, '.imageflow-write-0b6e3f4a-0000-4000-8000-000000000000.tmp'), 'staging');
  await writeFile(join(folder, 'template', '.DS_Store'), 'metadata');
  assert.equal(await captureBookStateRevision(folder), revision);
  const changes: [string, () => Promise<unknown>][] = [
    ['caption', () => writeFile(join(folder, 'photos.json'), JSON.stringify({ image: { path: 'photos/image.jpg', caption: 'New caption' } }))],
    ['spread', () => writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, spreads: [...project.spreads, { id: 'next', definition: 'cover' }] }))],
    ['text file', () => writeFile(join(folder, 'texts', 'note.md'), '# Changed note')],
    ['parameter file', () => writeFile(join(folder, 'files', 'route.gpx'), '<gpx><trk/></gpx>')],
    ['template file', () => writeFile(join(folder, 'template', 'styles.css'), newCss)],
    ['template addition', () => writeFile(join(folder, 'template', 'extra.css'), 'p {}')],
  ];
  const seen = new Set([revision]);
  for (const [name, change] of changes) {
    await change();
    const next = await captureBookStateRevision(folder);
    assert.ok(!seen.has(next), name + ' produces a new revision');
    seen.add(next);
  }
});

test('computeBookStateRevision does not depend on key order and drops only linked paths', async () => {
  const base = { schemaVersion: 1 as const, title: 'T', template: { id: 'sample', version: '1.0.0' }, spreads: [], texts: {}, files: {} };
  const inputs = (photos: object, contentDigests: Record<string, string>) => ({ project: base as never, photos: photos as never, contentDigests });
  const one = await computeBookStateRevision(inputs({ a: { path: 'photos/a.jpg', caption: 'x' }, b: { path: '/x/b.jpg', linked: true } }, { 'texts/a.md': '1', 'files/b': '2' }));
  const two = await computeBookStateRevision(inputs({ b: { linked: true, path: '/y/b.jpg' }, a: { caption: 'x', path: 'photos/a.jpg' } }, { 'files/b': '2', 'texts/a.md': '1' }));
  assert.equal(one, two);
  assert.notEqual(one, await computeBookStateRevision(inputs({ a: { path: 'photos/other.jpg', caption: 'x' }, b: { path: '/x/b.jpg', linked: true } }, { 'texts/a.md': '1', 'files/b': '2' })));
});

test('the portable book-state revision ignores orphaned texts and files but follows referenced ones', async (t) => {
  const folder = await makeProject(t);
  const revision = await captureBookStateRevision(folder);
  // `removeSources` leaves bytes behind for Undo; nothing references them, so they are not book state.
  await writeFile(join(folder, 'texts', 'orphan.md'), '# Removed');
  await writeFile(join(folder, 'files', 'orphan.gpx'), '<gpx/>');
  assert.equal(await captureBookStateRevision(folder), revision);
  await writeFile(join(folder, 'texts', 'note.md'), '# Changed');
  assert.notEqual(await captureBookStateRevision(folder), revision);
});

test('the portable book-state revision refuses a link that leaves the book', async (t) => {
  const folder = await makeProject(t);
  const outside = join(folder, '..', 'outside-' + Date.now() + '.css');
  await writeFile(outside, 'a {}');
  t.after(() => rm(outside, { force: true }));
  await symlink(outside, join(folder, 'template', 'linked.css'));
  await assert.rejects(captureBookStateRevision(folder), { code: 'source-outside-project' });
});

test('a capture tells saves of the manifests and photos from a source from changes of files', async (t) => {
  const folder = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-kinds-')));
  t.after(() => rm(folder, { recursive: true, force: true }));
  await mkdir(join(folder, 'template'));
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};');
  const save = (title: string) => writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title, template: { id: 'test', version: '1' }, spreads: [] }));
  await save('One');
  await writeFile(join(folder, 'photos.json'), '{}');
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const first = await index.capture();
  index.providedChanged();
  const provided = await index.capture();
  assert.notEqual(provided.observation, first.observation);
  assert.deepEqual([provided.revision, provided.content, provided.files], [first.revision, first.content, first.files]);
  await save('Two');
  index.invalidate('project.json');
  const saved = await index.capture();
  assert.notEqual(saved.revision, first.revision);
  assert.notEqual(saved.content, first.content);
  assert.equal(saved.files, first.files);
  // Also one reverted before anyone looked.
  index.invalidate('template/index.tsx');
  assert.notEqual((await index.capture()).files, first.files);
  const before = await index.capture();
  await writeFile(join(folder, 'template/new.ts'), '');
  assert.notEqual((await index.capture()).files, before.files);
});

test('a reload greys out the editor only for the project, its photo index or its template', () => {
  for (const path of [join('texts', 'day-1.md'), join('photos', 'a.jpg'), join('files', 'route.gpx')]) assert.equal(quietReloadPath(path), true, path);
  for (const path of ['project.json', 'photos.json', 'template', join('template', 'template.tsx')]) assert.equal(quietReloadPath(path), false, path);
});
