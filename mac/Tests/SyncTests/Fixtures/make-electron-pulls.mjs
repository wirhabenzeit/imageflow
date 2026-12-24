// What the Electron app leaves when it stops in the middle of a pull, and what it makes of that when it opens the book again: electron-pulls.json, for
// `ElectronPullTests` (mac/Tests/EditingTests). Everything in it is written by Electron's own code (desktop/sync-engine.ts, desktop/sync-pull.ts, desktop/persistence.ts)
// over a sync folder, by two Macs that are two folders here.
//   node make-electron-pulls.mjs             writes electron-pulls.json, which is committed; each time with other ids
//   node make-electron-pulls.mjs <folder>    writes it there instead
// It needs the repository's node_modules.
//
// The stops: every call by which that code changes a file goes through `fs` below, which counts them. At the chosen one, and at every one after it, it throws instead: the
// disk then is as a crash leaves it, `finally` blocks included.
import { createHash } from 'node:crypto';
import { cp, lstat, mkdir, mkdtemp, readdir, readFile, readlink, realpath, rename, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../../..');

// One time in each run; the names are drawn in no fixed order.
let made = 0;
globalThis.imageflowUUID = () => `00000000-0000-4000-8000-${String(++made).padStart(12, '0')}`;
const RealDate = Date, start = RealDate.parse('2026-12-01T10:00:00.000Z');
globalThis.Date = class extends RealDate { constructor(...values) { super(...(values.length ? values : [start])); } static now() { return start; } };

/** `left` calls still go through; undefined: all do. */
const stop = globalThis.imageflowStop = { left: undefined, at: undefined, names: [] };
stop.pass = (name) => {
  if (stop.left === undefined) return;
  if (stop.left === 0) { stop.at ??= name; throw new Error('Stopped at ' + name); }
  stop.left -= 1;
  stop.names.push(name);
};
const fs = `
import real, { constants } from 'node:fs/promises';
export * from 'node:fs/promises';
const { pass } = globalThis.imageflowStop;
const place = (path) => String(path).split('/').at(-1);
const wrap = (name) => (...given) => { pass(name + ' ' + place(given[0])); return real[name](...given); };
${['rename', 'rm', 'rmdir', 'mkdir', 'link', 'unlink', 'writeFile', 'copyFile', 'appendFile', 'truncate', 'chmod', 'utimes'].map((name) => `export const ${name} = async (...given) => wrap('${name}')(...given);`).join('\n')}
// Its own names are other ones each time.
export const mkdtemp = async (prefix) => { pass('mkdtemp ' + place(prefix)); const path = prefix + globalThis.imageflowUUID().slice(-6); await real.mkdir(path, { mode: 0o700 }); return path; };
export const open = async (path, flags, ...rest) => {
  const writes = typeof flags === 'number' ? (flags & (constants.O_WRONLY | constants.O_RDWR)) !== 0 : !!flags && flags !== 'r';
  if (writes) pass('open ' + place(path));
  const handle = await real.open(path, flags, ...rest);
  if (writes) for (const name of ['writeFile', 'write', 'appendFile', 'truncate']) { const own = handle[name].bind(handle); handle[name] = async (...given) => { pass(name + ' in ' + place(path)); return own(...given); }; }
  return handle;
};
export default { ...real, open, rename, rm, rmdir, mkdir, mkdtemp, link, unlink, writeFile, copyFile, appendFile, truncate, chmod, utimes };`;

await mkdir(join(root, '.build'), { recursive: true });
const out = await mkdtemp(join(root, '.build', 'electron-pulls-'));
let app;
try {
  await build({ stdin: { resolveDir: root, contents: `
    export { syncBook, stageSyncPull } from './desktop/sync-engine';
    export { remoteTips } from './desktop/sync-remote';
    export { folderRemote } from './desktop/sync-store-folder';
    export { readSyncState, resumeSyncPull, updateSyncState } from './desktop/sync-pull';
    export { acquireProjectLock, bookStateFolder, configurePersistence, recoverProjectSave } from './desktop/persistence';
    export { AssetFacts } from './desktop/asset-facts';
    export { loadProject } from './desktop/project';
    export { configureSourceStore, SourceStore } from './desktop/source-store';
    export { configureSourceAccess } from './desktop/source-access';
    export { configureRenditionCache } from './desktop/rendition-cache';
    export { configureProxyStore } from './desktop/proxy-store';` },
    bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: join(out, 'app.mjs'), logLevel: 'error',
    plugins: [{ name: 'stops', setup(build) {
      build.onResolve({ filter: /^node:(fs\/promises|crypto)$/ }, ({ path, namespace }) => (namespace === 'stops' ? { path, external: true } : { path, namespace: 'stops' }));
      build.onLoad({ filter: /.*/, namespace: 'stops' }, ({ path }) => ({ contents: path === 'node:crypto'
        ? "export * from 'node:crypto'; export { default } from 'node:crypto'; export const randomUUID = () => globalThis.imageflowUUID();" : fs }));
    } }] });
  app = await import(pathToFileURL(join(out, 'app.mjs')));
} finally { await rm(out, { recursive: true, force: true }); }

const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');
/** Every file of the fixtures once, by digest: its text, or its bytes in Base64. */
const contents = {};
function keep(bytes) {
  const digest = sha(bytes), text = bytes.toString('utf8');
  contents[digest] = Buffer.from(text, 'utf8').equals(bytes) ? { text } : { base64: bytes.toString('base64') };
  return digest;
}
/** What is in a folder, by path: a digest, `-> target` for a link, `/` for an empty folder. */
async function picture(folder, leaves = () => false) {
  const found = {};
  const walk = async (path) => {
    const names = (await readdir(join(folder, path))).sort();
    if (!names.length && path) found[path] = '/';
    for (const name of names) {
      const inner = path ? path + '/' + name : name;
      if (leaves(inner)) continue;
      const info = await lstat(join(folder, inner));
      if (info.isDirectory()) await walk(inner);
      else found[inner] = info.isSymbolicLink() ? '-> ' + await readlink(join(folder, inner)) : keep(await readFile(join(folder, inner)));
    }
  };
  if (await lstat(folder).catch(() => undefined)) await walk('');
  return found;
}
async function paint(files, folder) {
  await mkdir(folder, { recursive: true });
  for (const [path, value] of Object.entries(files)) {
    const place = join(folder, path);
    await mkdir(dirname(place), { recursive: true });
    if (value === '/') await mkdir(place, { recursive: true });
    else if (value.startsWith('-> ')) await symlink(value.slice(3), place);
    else await writeFile(place, contents[value].text ?? Buffer.from(contents[value].base64, 'base64'));
  }
}

const work = await realpath(await mkdtemp(join(tmpdir(), 'if-electron-pulls-')));
async function use(base) {
  await app.SourceStore.drain();
  await mkdir(join(base, 'cache'), { recursive: true });
  app.configurePersistence(join(base, 'persistence'));
  app.configureSourceStore(join(base, 'source-cache'));
  app.configureSourceAccess(join(base, 'source-access'));
  await app.configureRenditionCache(join(base, 'cache'), join(base, 'renditions'));
  await app.configureProxyStore(join(base, 'proxies'));
}
const book = (base) => join(base, 'Book.imageflow');
async function locked(base, step) {
  await use(base);
  const release = await app.acquireProjectLock(book(base));
  try { return await step(); } finally {
    stop.left = undefined;
    await app.AssetFacts.release(book(base));
    await app.SourceStore.drain();
    await release();
  }
}
/** The book and Electron's state of it, without what belongs to a running process. */
const look = async (base) => ({ book: await picture(book(base)),
  state: await picture(await app.bookStateFolder(book(base), true), (path) => path.startsWith('writer')) });
let places = 0;
/** The same on a Mac of its own. The book first: what Electron's record is older than was written after it. */
async function set(state) {
  const base = join(work, 'mac-' + ++places);
  await paint(state.book, book(base));
  await use(base);
  await paint(state.state, await app.bookStateFolder(book(base), true));
  return base;
}

/** As `loadProject` does it before it reads anything. The rest of opening changes nothing of this. */
const open = (base) => locked(base, async () => { await app.recoverProjectSave(book(base), {}); return app.resumeSyncPull(book(base)); });

const cases = [];
/** Each folder once: many cases end the same. */
const folders = [];
function folder(files) {
  const text = JSON.stringify(files), at = folders.findIndex((other) => JSON.stringify(other) === text);
  return at < 0 ? folders.push(files) - 1 : at;
}
async function add(name, state) {
  const base = await set(state);
  const warn = console.warn;
  console.warn = () => {};
  let opened, error;
  try { opened = await open(base); } catch (thrown) { error = thrown.message.replaceAll(work, ''); } finally { console.warn = warn; }
  const after = await look(base);
  // The history has another time and number in each: nothing here is about it.
  delete after.state['history/ledger.jsonl'];
  cases.push({ name, book: folder(state.book), state: folder(state.state), ...(error ? { error } : { finished: opened }), after: { book: folder(after.book), state: folder(after.state) } });
}

const read = async (base, path) => JSON.parse(await readFile(join(book(base), path), 'utf8'));
const json = (value) => JSON.stringify(value, null, 2) + '\n';
const jpeg = async (color) => { const { default: sharp } = await import('sharp'); return sharp({ create: { width: 12, height: 8, channels: 3, background: color } }).jpeg().toBuffer(); };

try {
  // A small book with a file in each place: texts, files, a template with folders, an original of its own.
  const [a, b] = [join(work, 'desktop'), join(work, 'laptop')];
  const files = {
    'project.json': json({ schemaVersion: 1, title: 'Before', template: { id: 'small', version: '1' },
      texts: { intro: 'texts/intro.md', more: 'texts/more.md' }, files: { track: 'files/track.gpx' }, spreads: [{ id: 'one', definition: 'photo', params: { photo: 'shore' } }] }),
    'photos.json': json({ shore: { path: 'photos/shore.jpg', caption: 'Shore' }, hill: { path: 'photos/hill.jpg', caption: 'Hill' } }),
    'texts/intro.md': 'Hello\n', 'texts/more.md': 'More\n', 'files/track.gpx': '<gpx/>\n',
    'template/index.tsx': 'export default {};\n',
    'template/Style.css': 'p { color: red; }\n', 'template/old/gone.txt': 'goes\n', 'template/parts/kept.txt': 'stays\n', 'template/parts/changed.txt': 'before\n',
  };
  for (const [path, text] of Object.entries(files)) { await mkdir(dirname(join(book(a), path)), { recursive: true }); await writeFile(join(book(a), path), text); }
  await mkdir(join(book(a), 'photos'));
  await writeFile(join(book(a), 'photos/shore.jpg'), await jpeg('blue'));
  await writeFile(join(book(a), 'photos/hill.jpg'), await jpeg('green'));
  await mkdir(join(work, 'Remote'));
  const remote = app.folderRemote(join(work, 'Remote')), remoteId = await remote.remoteId();
  const load = (base) => app.loadProject(book(base), join(base, 'cache'));
  const sync = (base) => locked(base, async () => {
    const outcome = await app.syncBook({ remote, book: await load(base) });
    await app.updateSyncState(book(base), (state) => ({ ...state, remoteId, enabled: true }));
    return outcome;
  });
  await sync(a);
  await cp(book(a), book(b), { recursive: true });
  await sync(b);

  // The other Mac changes something of every kind.
  const project = await read(a, 'project.json'), photos = await read(a, 'photos.json');
  project.title = 'After';
  project.texts.extra = 'texts/deep/extra.md';
  delete project.texts.more;
  photos.shore.caption = 'Shore, later';
  delete photos.hill;
  for (const [path, text] of Object.entries({ 'project.json': json(project), 'photos.json': json(photos), 'texts/intro.md': 'Hello again\n', 'texts/deep/extra.md': 'Extra\n', 'files/track.gpx': '<gpx>2</gpx>\n',
    'template/parts/changed.txt': 'after\n', 'template/new/nested/file.txt': 'new\n' })) { await mkdir(dirname(join(book(a), path)), { recursive: true }); await writeFile(join(book(a), path), text); }
  await rm(join(book(a), 'template/old'), { recursive: true });
  // Only in case, which a volume may ignore.
  await rename(join(book(a), 'template/Style.css'), join(book(a), 'template/style.css'));
  await writeFile(join(book(a), 'photos/shore.jpg'), await jpeg('yellow'));
  await sync(a);
  const [tip] = await app.remoteTips(remote, project.bookId);

  // This Mac stages it. What its record knows besides stays through all of it.
  const shore = sha(await readFile(join(book(b), 'photos/shore.jpg')));
  await locked(b, async () => app.stageSyncPull(remote, await load(b), tip));
  const before = await app.readSyncState(book(b));
  await app.updateSyncState(book(b), ({ pull: _, ...state }) => ({ ...state, startWith: '00000000-0000-4000-9000-000000000001',
    copiedFrom: { bookId: '00000000-0000-4000-9000-000000000002', remoteId, originals: { shore: { digest: shore, ext: '.jpg' } } },
    abandoned: { targetCommit: tip.commitId, error: 'An earlier one.', at: '2026-11-30T10:00:00.000Z' } }));
  const marks = sha(Buffer.from('{}'));
  // What a sync has found out about this Mac's photos by then, in the form `stagePull` gives it.
  const marker = { ...before.pull, staleOriginals: { 'photos/shore.jpg': shore }, localDigests: { hill: shore }, localKeys: { shore: marks, hill: marks }, localProps: { shore: marks, hill: marks },
    conflictCopy: '/Users/me/Book (Conflict 2026-12-01 09.00.00).imageflow' };
  const staged = await look(b);
  await add('staged, and not marked', staged);

  /** Runs `step` on a Mac with `state` and stops it at each of its calls in turn, until it comes through. */
  async function stops(name, state, step) {
    let last;
    for (let count = 0; ; count++) {
      const base = await set(state);
      stop.at = undefined; stop.names = [];
      const warn = console.warn;
      console.warn = () => {};
      try { await locked(base, async () => { stop.left = count; return step(base); }); } catch (error) { if (!stop.at) throw error; } finally { stop.left = undefined; console.warn = warn; }
      const now = await look(base);
      if (!stop.at) return now;
      // Many calls change nothing that lasts.
      const seen = JSON.stringify(now).replace(/00000000-0000-4000-8000-[0-9]{12}|(?<=save-)[0-9]{6}/g, '');
      if (seen !== last) await add(`${name}: before ${count + 1}, ${stop.at.replace(/-?[0-9a-f]{8}-[0-9a-f-]{27}/g, '').replace(/[0-9a-f]{64}/g, 'blob').replace(/save-[0-9]{6}/, 'save-')}`, now);
      last = seen;
    }
  }
  const mark = (base) => app.updateSyncState(book(base), (state) => ({ ...state, pull: marker }));
  const marked = await stops('marking', staged, mark);
  await add('marked', marked);
  const resume = (base) => app.resumeSyncPull(book(base));
  await stops('pulling', marked, resume);

  // One that cannot be finished: nothing of it done, and half done.
  const found = cases.filter(({ state }) => folders[state]['sync/sync.json'] === marked.state['sync/sync.json']).find(({ book }) => folders[book]['files/track.gpx'] !== marked.book['files/track.gpx']);
  const half = { book: folders[found.book], state: folders[found.state] };
  const change = (state, { book = {}, staged = {}, state: more = {} }) => {
    const next = structuredClone({ book: state.book, state: state.state });
    const apply = (files, changes) => { for (const [path, value] of Object.entries(changes)) {
      for (const known of Object.keys(files)) if (known === path || (value !== undefined && known.startsWith(path + '/'))) delete files[known];
      if (value !== undefined) files[path] = value;
    } };
    apply(next.book, book);
    apply(next.state, Object.fromEntries(Object.entries(staged).map(([digest, value]) => ['sync/staged/' + digest, value])));
    apply(next.state, more);
    return next;
  };
  const blob = JSON.parse(contents[marked.state['sync/staged/' + tip.stateDigest]].text), damaged = keep(Buffer.from('damaged')), mine = keep(Buffer.from('mine\n'));
  const lost = blob.content['texts/deep/extra.md'];
  for (const [when, state] of [['at the start', marked], ['half-way', half]]) {
    await add('the staged state is missing, ' + when, change(state, { staged: { [tip.stateDigest]: undefined } }));
    await add('the staged state is damaged, ' + when, change(state, { staged: { [tip.stateDigest]: damaged } }));
    await add('a staged file is missing, ' + when, change(state, { staged: { [lost]: undefined } }));
    await add('a staged file is damaged, ' + when, change(state, { staged: { [lost]: damaged } }));
    await add('nothing is staged any more, ' + when, change(state, { staged: Object.fromEntries(Object.keys(state.state).filter((path) => path.startsWith('sync/staged/')).map((path) => [path.slice(12), undefined])) }));
    await add('a folder is in the way, ' + when, change(state, { book: { 'files/track.gpx': undefined, 'files/track.gpx/inside.txt': mine } }));
    await add('a link is in the way, ' + when, change(state, { book: { 'texts/intro.md': '-> more.md' } }));
    await add('a template file is a link that goes, ' + when, change(state, { book: { 'template/shortcut': '-> parts' } }));
    await add('a text was edited since, ' + when, change(state, { book: { 'texts/intro.md': mine } }));
    await add('a file came into the template, ' + when, change(state, { book: { 'template/mine.txt': mine } }));
    await add('the original was replaced since, ' + when, change(state, { book: { 'photos/shore.jpg': mine } }));
    await add('the pictures’ facts are damaged, ' + when, change(state, { book: { 'assets-meta.json': damaged } }));
  }
  // Giving up, cut off.
  await stops('giving up', change(half, { staged: { [lost]: undefined } }), resume);
} finally {
  await app.SourceStore.drain();
  await rm(work, { recursive: true, force: true });
}

const [other] = process.argv.slice(2);
const used = new Set(folders.flatMap(Object.values));
await writeFile(join(other ?? here, 'electron-pulls.json'), JSON.stringify({ contents: Object.fromEntries(Object.entries(contents).filter(([digest]) => used.has(digest)).sort(([a], [b]) => (a < b ? -1 : 1))), folders, cases }, null, 1) + '\n');
for (const { name, finished, error } of cases) console.log((error ? 'refused: ' + error : finished ? 'finished' : 'opened') + '\t' + name);
