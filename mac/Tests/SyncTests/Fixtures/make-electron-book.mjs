// A book that the Electron app's own sync (desktop/sync-engine.ts) sent to a sync folder, and what that app makes of a book that Swift sent there. For
// `ElectronBookTests` (mac/Tests/SyncTests).
//   node make-electron-book.mjs                    writes electron-book/, which is committed; each time with other ids. `sent.json` has the book as Electron has it
//   node make-electron-book.mjs continue <folder>  downloads the book there, prints it, edits it, sends that, and prints the book again
// It needs the repository's node_modules.
import { cp, mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../../..');
await mkdir(join(root, '.build'), { recursive: true });
const out = await mkdtemp(join(root, '.build', 'electron-book-'));
let app;
try {
  await build({ stdin: { resolveDir: root, contents: `
    export { syncBook, cloneFromRemote } from './desktop/sync-engine';
    export { remoteBooks } from './desktop/sync-remote';
    export { folderRemote } from './desktop/sync-store-folder';
    export { updateSyncState } from './desktop/sync-pull';
    export { acquireProjectLock, configurePersistence } from './desktop/persistence';
    export { AssetFacts } from './desktop/asset-facts';
    export { loadProject } from './desktop/project';
    export { configureSourceStore, SourceStore } from './desktop/source-store';
    export { configureSourceAccess } from './desktop/source-access';
    export { configureRenditionCache } from './desktop/rendition-cache';
    export { configureProxyStore } from './desktop/proxy-store';` },
    bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: join(out, 'app.mjs'), logLevel: 'error' });
  app = await import(pathToFileURL(join(out, 'app.mjs')));
} finally { await rm(out, { recursive: true, force: true }); }

const work = await realpath(await mkdtemp(join(tmpdir(), 'if-electron-book-')));
const json = (value) => JSON.stringify(value, null, 2) + '\n';
async function write(folder, files) {
  for (const [path, contents] of Object.entries(files)) { await mkdir(dirname(join(folder, path)), { recursive: true }); await writeFile(join(folder, path), contents); }
}
/** The files of the book that sync, as text. */
async function describe(folder) {
  const files = {};
  for (const entry of await readdir(folder, { recursive: true, withFileTypes: true })) {
    const path = join(entry.parentPath, entry.name).slice(folder.length + 1);
    if (entry.isFile() && /^(project\.json|photos\.json|texts\/.*|files\/.*|template\/.*)$/.test(path)) files[path] = await readFile(join(folder, path), 'utf8');
  }
  return files;
}
async function use(base) {
  await app.SourceStore.drain();
  await mkdir(join(base, 'cache'), { recursive: true });
  app.configurePersistence(join(base, 'persistence'));
  app.configureSourceStore(join(base, 'source-cache'));
  app.configureSourceAccess(join(base, 'source-access'));
  await app.configureRenditionCache(join(base, 'cache'), join(base, 'renditions'));
  await app.configureProxyStore(join(base, 'proxies'));
}
async function sync(remote, folder, base) {
  const release = await app.acquireProjectLock(folder);
  try {
    const outcome = await app.syncBook({ remote, book: await app.loadProject(folder, join(base, 'cache')) });
    const remoteId = await remote.remoteId();
    await app.updateSyncState(folder, (state) => ({ ...state, remoteId, enabled: true }));
    return outcome;
  } finally {
    await app.AssetFacts.release(folder);
    await app.SourceStore.drain();
    await release();
  }
}

const [mode, given] = process.argv.slice(2);
try {
  await use(work);
  if (!mode) {
    const { default: sharp } = await import('sharp');
    const place = join(here, 'electron-book'), folder = join(work, 'Book.imageflow');
    const project = { schemaVersion: 1, title: 'From Electron', template: { id: 'small', version: '1' }, texts: { intro: 'texts/intro.md' }, files: { track: 'files/track.gpx' },
      spreads: [{ id: 'one', definition: 'photo', params: { photo: 'shore' } }] };
    await write(folder, { 'project.json': json(project), 'photos.json': json({ shore: { path: 'photos/shore.jpg', caption: 'Shore 🌊' } }), 'texts/intro.md': 'Hello\n\nThere\n', 'files/track.gpx': '<gpx/>\n',
      'template/index.tsx': 'export default {};\n', 'template/parts/Style.css': 'p { color: red; }\n',
      'photos/shore.jpg': await sharp({ create: { width: 12, height: 8, channels: 3, background: 'blue' } }).jpeg().toBuffer() });
    await rm(place, { recursive: true, force: true });
    await mkdir(join(place, 'remote'), { recursive: true });
    const remote = app.folderRemote(join(place, 'remote'));
    await sync(remote, folder, work);
    const first = await describe(folder);
    const next = JSON.parse(first['project.json']);
    next.title = 'From Electron, later';
    await write(folder, { 'project.json': json(next), 'texts/intro.md': 'Hello\n\nThere, again\n' });
    await sync(remote, folder, work);
    await writeFile(join(place, 'sent.json'), json({ first, last: await describe(folder) }));
  } else {
    const remote = app.folderRemote(given), [{ tips }] = await app.remoteBooks(remote);
    const folder = await app.cloneFromRemote({ remote, tip: tips.at(-1), destination: join(work, 'Clone.imageflow'), remoteId: await remote.remoteId() });
    const found = await describe(folder), project = JSON.parse(found['project.json']);
    project.title += ', and Electron';
    await write(folder, { 'project.json': json(project), 'template/electron.txt': 'new\n' });
    const outcome = await sync(remote, folder, work);
    console.log(JSON.stringify({ tips: tips.length, found, sent: await describe(folder), outcome: outcome.status ?? outcome.action ?? Object.keys(outcome) }));
  }
} finally {
  await app.SourceStore.drain();
  await rm(work, { recursive: true, force: true });
}
