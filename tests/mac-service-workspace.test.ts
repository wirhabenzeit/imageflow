import assert from 'node:assert/strict';
import { test } from 'node:test';
import { lstat, mkdir, mkdtemp, readFile, readdir, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { cleanupProjectWorkspace, createProjectWorkspace } from '../mac/service/workspace';
import type { ProjectWorkspace } from '../mac/service/workspace';

async function tempRoot(t: { after: (fn: () => Promise<void>) => void }, label: string) {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-mac-workspace-' + label + '-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  return root;
}

const fixtureProjectJson = (title: string) => JSON.stringify({
  schemaVersion: 1,
  title,
  template: { id: 'fixture-template', version: '1.0.0' },
  params: {},
  spreads: [],
}, null, 2) + '\n';

async function fixtureStarter(root: string, title = 'Fixture Starter') {
  const starter = join(root, 'starter');
  const shared = join(root, 'shared');
  await mkdir(join(starter, 'template'), { recursive: true });
  await mkdir(join(shared, 'photos'), { recursive: true });
  await writeFile(join(starter, 'project.json'), fixtureProjectJson(title));
  await writeFile(join(starter, 'photos.json'), JSON.stringify({
    hero: { path: 'photos/hero.jpg', title: 'Fixture hero' },
  }, null, 2) + '\n');
  await writeFile(join(starter, 'template/index.tsx'), '// fixture starter\n');
  // The photo lives only in the sibling shared folder, like the real samples; copySample fills it in.
  await writeFile(join(shared, 'photos/hero.jpg'), 'shared fixture photo bytes');
  return { starter, shared };
}

async function fixtureBook(root: string, name = 'My Real Book.imageflow', title = 'My Real Book') {
  const folder = join(root, name);
  await mkdir(join(folder, 'template'), { recursive: true });
  await mkdir(join(folder, 'texts'), { recursive: true });
  await writeFile(join(folder, 'project.json'), fixtureProjectJson(title));
  await writeFile(join(folder, 'photos.json'), '{}\n');
  await writeFile(join(folder, 'template/index.tsx'), '// user template\n');
  await writeFile(join(folder, 'texts/note.md'), '# Do not delete this note\n');
  return folder;
}

const exists = (path: string) => lstat(path).then(() => true, () => false);

test('disposable workspace copies a starter with shared photos and cleans only its own folder', async (t) => {
  const root = await tempRoot(t, 'disposable');
  const { starter, shared } = await fixtureStarter(root);
  const workRoot = join(root, 'work');

  const workspace = await createProjectWorkspace({ workRoot, starterFolder: starter });
  assert.equal(workspace.mode, 'disposable');
  assert.equal(workspace.ownsBook, true);
  const canonicalWork = await realpath(workRoot);
  assert.equal(workspace.workRoot, canonicalWork);
  assert.equal(dirname(workspace.root), join(canonicalWork, 'workspaces'));
  assert.match(basename(workspace.root), /^workspace-/);
  assert.equal(workspace.bookFolder, join(workspace.root, 'Fixture Starter.imageflow'));
  assert.equal(workspace.cache, join(workspace.root, 'cache'));
  assert.equal(workspace.persistence, join(workspace.root, 'persistence'));
  assert.equal(workspace.sourceCache, join(workspace.root, 'source-cache'));
  for (const directory of [workspace.cache, workspace.persistence, workspace.sourceCache]) {
    assert.ok((await lstat(directory)).isDirectory());
  }
  assert.equal(await readFile(join(workspace.bookFolder, 'project.json'), 'utf8'), fixtureProjectJson('Fixture Starter'));
  assert.equal(await readFile(join(workspace.bookFolder, 'photos/hero.jpg'), 'utf8'), 'shared fixture photo bytes');
  // The source starter and its shared folder are read only.
  assert.equal(await exists(join(starter, 'photos/hero.jpg')), false);
  assert.equal(await readFile(join(shared, 'photos/hero.jpg'), 'utf8'), 'shared fixture photo bytes');

  await workspace.cleanup();
  assert.equal(await exists(workspace.root), false);
  assert.equal(await exists(workspace.bookFolder), false);
  assert.equal(await exists(canonicalWork), true);
  assert.equal(await exists(join(starter, 'project.json')), true);
  // Idempotent: a second cleanup is a no-op.
  await cleanupProjectWorkspace(workspace);
});

test('persistent workspace leaves the user book in place and cleanup removes only service scratch', async (t) => {
  const root = await tempRoot(t, 'persistent');
  const { starter } = await fixtureStarter(root);
  const workRoot = join(root, 'work');
  const book = await fixtureBook(root);
  const before = new Map([
    ['project.json', await readFile(join(book, 'project.json'), 'utf8')],
    ['photos.json', await readFile(join(book, 'photos.json'), 'utf8')],
    ['texts/note.md', await readFile(join(book, 'texts/note.md'), 'utf8')],
    ['template/index.tsx', await readFile(join(book, 'template/index.tsx'), 'utf8')],
  ]);
  const beforeEntries = (await readdir(book)).sort();

  const workspace = await createProjectWorkspace({ workRoot, starterFolder: starter, projectFolder: book });
  assert.equal(workspace.mode, 'persistent');
  assert.equal(workspace.ownsBook, false);
  assert.equal(workspace.bookFolder, await realpath(book));
  assert.equal(dirname(workspace.root), join(await realpath(workRoot), 'workspaces'));
  assert.equal(dirname(workspace.bookFolder) !== workspace.root, true);
  assert.equal(workspace.root === workspace.bookFolder || workspace.root.startsWith(workspace.bookFolder + '/'), false);
  assert.equal(workspace.bookFolder.startsWith(workspace.root + '/'), false);
  for (const directory of [workspace.root, workspace.cache, workspace.persistence, workspace.sourceCache]) {
    assert.ok((await lstat(directory)).isDirectory());
  }
  // The book is untouched: no markers, caches or persistence written into it.
  assert.deepEqual((await readdir(book)).sort(), beforeEntries);
  for (const [path, text] of before) assert.equal(await readFile(join(book, path), 'utf8'), text);

  await workspace.cleanup();
  assert.equal(await exists(workspace.root), false);
  assert.deepEqual((await readdir(book)).sort(), beforeEntries);
  for (const [path, text] of before) assert.equal(await readFile(join(book, path), 'utf8'), text);
  assert.equal(await exists(await realpath(workRoot)), true);
  await cleanupProjectWorkspace(workspace);
  assert.equal(await readFile(join(book, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');
});

test('workspaces sharing a work folder are isolated and cleanup leaves siblings alone', async (t) => {
  const root = await tempRoot(t, 'shared-work');
  const { starter } = await fixtureStarter(root);
  const workRoot = join(root, 'work');
  const book = await fixtureBook(root);
  const first = await createProjectWorkspace({ workRoot, starterFolder: starter });
  const second = await createProjectWorkspace({ workRoot, starterFolder: starter, bookName: 'Second starter' });
  const persistent = await createProjectWorkspace({ workRoot, starterFolder: starter, projectFolder: book });
  assert.notEqual(first.root, second.root);
  assert.notEqual(first.root, persistent.root);
  assert.notEqual(second.root, persistent.root);
  assert.equal(await readFile(join(second.bookFolder, 'project.json'), 'utf8'), fixtureProjectJson('Fixture Starter'));

  await first.cleanup();
  assert.equal(await exists(first.root), false);
  assert.equal(await readFile(join(second.bookFolder, 'project.json'), 'utf8'), fixtureProjectJson('Fixture Starter'));
  assert.ok(await exists(second.root));
  assert.equal(await readFile(join(book, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');

  await second.cleanup();
  assert.equal(await exists(second.root), false);
  assert.ok(await exists(persistent.root));
  assert.ok(await exists(persistent.cache));

  await persistent.cleanup();
  assert.equal(await exists(persistent.root), false);
  assert.equal(await readFile(join(book, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');
  assert.equal(await exists(await realpath(workRoot)), true);
});

test('persistent selection rejects malformed books and paths that overlap the work folder before creating anything', async (t) => {
  const root = await tempRoot(t, 'prerequisites');
  const { starter } = await fixtureStarter(root);
  const workRoot = join(root, 'work');

  const malformed = join(root, 'Malformed.imageflow');
  await mkdir(malformed);
  await writeFile(join(malformed, 'project.json'), '{ not json\n');
  await writeFile(join(malformed, 'photos.json'), '{}\n');
  await assert.rejects(createProjectWorkspace({ workRoot, starterFolder: starter, projectFolder: malformed }), /project\.json/);
  assert.equal(await exists(workRoot), false);

  // A book inside the disposable work folder would be deleted with the work folder by the app; refuse it without
  // creating a workspace or changing the book.
  const inside = await fixtureBook(workRoot, 'Inside Work.imageflow', 'Inside Work');
  await assert.rejects(createProjectWorkspace({ workRoot, starterFolder: starter, projectFolder: inside }),
    /inside the disposable service work folder/);
  assert.equal(await exists(join(workRoot, 'workspaces')), false);
  assert.equal(await readFile(join(inside, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');

  // A work folder inside the book would put service scratch in the user's book; refuse without creating it.
  const outsideBook = await fixtureBook(root, 'Outside.imageflow', 'Outside');
  const nestedWork = join(outsideBook, 'service-scratch');
  await assert.rejects(createProjectWorkspace({ workRoot: nestedWork, starterFolder: starter, projectFolder: outsideBook }),
    /work folder must be outside the book folder/);
  assert.equal(await exists(nestedWork), false);
  assert.equal(await readFile(join(outsideBook, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');

  // An alternate starter must not disable protection of the bundled original.
  await assert.rejects(createProjectWorkspace({ workRoot, starterFolder: starter, projectFolder: join(process.cwd(), 'sample', 'starter') }),
    /built-in starter source is not a persistent book/);
  await assert.rejects(createProjectWorkspace({ workRoot, starterFolder: starter, projectFolder: starter }),
    /built-in starter source is not a persistent book/);
  assert.equal(await exists(join(workRoot, 'workspaces')), false);
  assert.equal(await exists(join(starter, 'photos/hero.jpg')), false);
});

test('cleanup refuses forged or tampered workspaces and never follows links out of a disposable workspace', async (t) => {
  const root = await tempRoot(t, 'cleanup-safety');
  const { starter } = await fixtureStarter(root);
  const workRoot = join(root, 'work');
  const book = await fixtureBook(root);

  // A real looking book directory placed under workspaces/ without a marker is refused.
  const fakeRoot = join(workRoot, 'workspaces', 'workspace-user-book');
  await mkdir(fakeRoot, { recursive: true });
  await writeFile(join(fakeRoot, 'project.json'), fixtureProjectJson('User book'));
  const forged = {
    mode: 'persistent', workRoot: await realpath(workRoot), root: await realpath(fakeRoot), bookFolder: await realpath(fakeRoot),
    cache: join(fakeRoot, 'cache'), persistence: join(fakeRoot, 'persistence'), sourceCache: join(fakeRoot, 'source-cache'),
    ownsBook: false, token: 'not-created-by-imageflow', cleanup: async () => {},
  } as ProjectWorkspace;
  await assert.rejects(cleanupProjectWorkspace(forged), /no ImageFlow workspace marker/);
  assert.equal(await readFile(join(fakeRoot, 'project.json'), 'utf8'), fixtureProjectJson('User book'));

  // Tampering with a persistent marker makes cleanup refuse and leaves both scratch and the book.
  const persistent = await createProjectWorkspace({ workRoot, starterFolder: starter, projectFolder: book });
  const markerPath = join(persistent.root, '.imageflow-workspace.json');
  const marker = JSON.parse(await readFile(markerPath, 'utf8'));
  await writeFile(markerPath, JSON.stringify({ ...marker, token: 'different-token' }) + '\n');
  await assert.rejects(cleanupProjectWorkspace(persistent), /token does not match/);
  assert.ok(await exists(persistent.root));
  assert.equal(await readFile(join(book, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');
  // Restore the marker so temp cleanup has a valid workspace too (the temp root removal is outside the module).
  await writeFile(markerPath, JSON.stringify(marker) + '\n');
  await persistent.cleanup();
  assert.equal(await exists(persistent.root), false);

  // Replacing a workspace root with a symlink to the user's book is refused, and the book survives.
  const disposable = await createProjectWorkspace({ workRoot, starterFolder: starter });
  await rm(disposable.root, { recursive: true, force: true });
  await symlink(book, disposable.root);
  await assert.rejects(cleanupProjectWorkspace(disposable), /not a real directory/);
  assert.equal(await readFile(join(book, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');

  // A symlink placed inside a disposable workspace is removed as a link; its target (a user's book) is untouched.
  const linked = await createProjectWorkspace({ workRoot, starterFolder: starter });
  await symlink(book, join(linked.root, 'escape'));
  await linked.cleanup();
  assert.equal(await exists(linked.root), false);
  assert.equal(await exists(join(linked.root, 'escape')), false);
  assert.equal(await readFile(join(book, 'texts/note.md'), 'utf8'), '# Do not delete this note\n');
});
