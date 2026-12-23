import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import sharp from 'sharp';
import { createNodeBackend } from '../mac/service/backend';
import type { TemplateReader } from '../mac/service/template-reader';
import fsPromises from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import { approveSources, approvedSource, chosenFolders, transferSourceAccess, configureSourceAccess, rememberChosenFolder, approveNetwork, bookTrusted, approvedNetwork } from '../desktop/source-access';
import { AssetFacts } from '../desktop/asset-facts';
import { SourceStore } from '../desktop/source-store';
import type { TemplateInfo } from '../src/desktop';
import { mm, printFormat } from '../src/format';

// A disposable copy of a book (`mac/run.mjs --book PATH`) is a new folder, which the approvals of the original's linked
// pictures are not keyed by; the service carries them over, as Save a Copy does in the desktop app, and writes neither
// the original's registry nor the app's. Temporary user data, no window, no browser.

const layout = { parameters: {}, boxes: {}, elements: {} };
const all = (length: ReturnType<typeof mm>) => ({ top: length, right: length, bottom: length, left: length });
const wrap = { kind: 'wrap', height: mm(106), panels: { back: mm(106), front: mm(106) },
  widths: { kind: 'fixed', value: { spine: mm(6) } }, outer: { kind: 'wrap', insets: all(mm(3)) },
  safe: { back: all(mm(5)), spine: all(mm(1)), front: all(mm(5)) }, foldAvoidance: { back: mm(5), front: mm(5) },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow', maxFileSize: 250_000_000 } };
const info = {
  id: 'plain', version: '1', parameters: {}, controls: [], network: [],
  spreads: { one: { label: 'First layout', span: 'spread', ...layout } },
  coverLayouts: { plain: { label: 'Plain cover', ...layout } },
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), pageCount: { min: 2, max: 100, step: 2 } }),
  coverFormats: { square: wrap }, formatId: 'square', formats: { square: 'Square' },
} as unknown as TemplateInfo;
const templates: TemplateReader = { info: async () => info, defaults: () => Promise.reject(new Error('Nothing here asks for them.')), titles: async () => ({}), close: async () => {} };

type Summary = { value: { sources: Record<string, { state: string }> } };
const registry = async (directory: string) => Object.fromEntries(await Promise.all((await readdir(directory).catch(() => [])).sort()
  .map(async (name) => [name, await readFile(join(directory, name), 'utf8')] as const)));

async function setup(t: TestContext, links = 3) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-copy-approvals-')));
  const userData = join(work, 'user-data');
  const store = join(userData, 'source-access');
  const external = join(work, 'originals');
  // The service's work folder is made in the temporary folder: this one, so that the copy's store can be found.
  const temporary = join(work, 'tmp');
  await mkdir(temporary);
  const previous = process.env.TMPDIR;
  process.env.TMPDIR = temporary;
  const folder = join(work, 'Mine.imageflow');
  await Promise.all([mkdir(external), mkdir(join(folder, 'template'), { recursive: true })]);
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  const photos: Record<string, { path: string; linked: true }> = {};
  for (let i = 0; i < links; i++) {
    const path = join(external, 'p' + i + '.png');
    await sharp({ create: { width: 40, height: 30, channels: 3, background: '#336699' } }).png().toFile(path);
    photos['p' + i] = { path, linked: true };
  }
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Mine', template: { id: 'plain', version: '1' }, spreads: [{ id: 'first', definition: 'one' }] }));
  await writeFile(join(folder, 'photos.json'), JSON.stringify(photos));
  const backends: Awaited<ReturnType<typeof createNodeBackend>>[] = [];
  t.after(async () => {
    if (previous === undefined) delete process.env.TMPDIR; else process.env.TMPDIR = previous;
    for (const backend of backends) await backend.close().catch(() => {});
    await SourceStore.drain();
    await AssetFacts.release(folder).catch(() => {});
    configureSourceAccess(join(work, 'elsewhere'));
    await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  });
  async function open(options: { copy?: boolean }) {
    const backend = await createNodeBackend({ userData, templates, book: options.copy ? folder : '', edit: options.copy ? '' : folder });
    backends.push(backend);
    backend.setJobListener(() => {});
    const states = async () => Object.fromEntries(Object.entries(((await backend.call('currentProject', [])) as Summary).value.sources)
      .map(([key, status]) => [key, status.state]));
    return { backend, states };
  }
  /** What the copy keeps in its own workspace store, by file. */
  const copyStore = async () => {
    const found: Record<string, unknown>[] = [];
    for (const service of await readdir(temporary)) {
      const spaces = join(temporary, service, 'workspaces');
      for (const space of await readdir(spaces).catch(() => [])) {
        const directory = join(spaces, space, 'source-access');
        for (const name of (await readdir(directory).catch(() => [])).filter((name) => name.endsWith('.json'))) found.push(JSON.parse(await readFile(join(directory, name), 'utf8')));
      }
    }
    return found;
  };
  const approve = (...ids: string[]) => approveSources(folder, ids.map((id) => ({ kind: 'photo' as const, path: photos[id].path, linked: true, key: 'photo:' + id })));
  return { work, userData, store, folder, external, photos, open, approve, copyStore, use: () => configureSourceAccess(store) };
}

test('a disposable copy shows the links approved for the original book as available, and the others still unapproved', async (t) => {
  const { store, use, approve, open, copyStore, photos } = await setup(t);
  use();
  await approve('p0', 'p1');
  const before = await registry(store);
  assert.equal(Object.keys(before).length, 1);
  const { states } = await open({ copy: true });
  assert.deepEqual(await states(), { 'photo:p0': 'available', 'photo:p1': 'available', 'photo:p2': 'unapproved' });
  assert.deepEqual(await registry(store), before, 'the app\'s registry, which holds the original book\'s approvals, is not written');
  assert.deepEqual(await copyStore(), [{ 'photo:p0': { path: photos.p0.path }, 'photo:p1': { path: photos.p1.path } }]);
});

test('the original book keeps its approvals, and the copy is not trusted for network access', async (t) => {
  const { store, use, approve, open, copyStore, folder } = await setup(t);
  use();
  await approve('p0');
  await approveNetwork(folder, ['https://tiles.example']);
  const before = await registry(store);
  await open({ copy: true });
  assert.deepEqual(await registry(store), before);
  assert.deepEqual(Object.keys((await copyStore())[0]), ['photo:p0'], 'neither the sites nor the trust come along');
  const inPlace = await open({ copy: false });
  assert.deepEqual(await inPlace.states(), { 'photo:p0': 'available', 'photo:p1': 'unapproved', 'photo:p2': 'unapproved' });
  assert.deepEqual(await approvedNetwork(folder), ['https://tiles.example']);
  assert.equal(await bookTrusted(folder), true);
});

test('the folders chosen for the original book come with the approvals, to the copy only', async (t) => {
  const { store, use, approve, open, copyStore, folder, external, photos } = await setup(t);
  use();
  await approve('p0');
  await rememberChosenFolder(folder, external);
  const before = await registry(store);
  await open({ copy: true });
  assert.deepEqual(await registry(store), before);
  assert.deepEqual(await chosenFolders(folder), [external]);
  assert.deepEqual(await copyStore(), [{ 'photo:p0': { path: photos.p0.path }, ['folder:' + external]: { path: external } }]);
});

test('a transfer writes the registry once, however many links the book has', async (t) => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-transfer-')));
  t.after(() => rm(root, { recursive: true, force: true }));
  configureSourceAccess(join(root, 'source-access'));
  t.after(() => configureSourceAccess(join(root, 'elsewhere')));
  const [from, to] = [join(root, 'from'), join(root, 'to')];
  await Promise.all([mkdir(from), mkdir(to)]);
  const links = Array.from({ length: 1200 }, (_, i) => ({ kind: 'markdown' as const, id: 'n' + i, key: `markdown:n${i}` as const, path: join(root, 'n' + i + '.md'), linked: true, name: 'n' + i + '.md' }));
  for (const link of links.slice(0, 1100)) await writeFile(link.path, '');
  await approveSources(from, links.slice(0, 1100).map((link) => ({ kind: 'markdown' as const, path: link.path, linked: true, key: link.key })));
  const renames = t.mock.method(fsPromises, 'rename');
  syncBuiltinESMExports();
  t.after(() => { renames.mock.restore(); syncBuiltinESMExports(); });
  await transferSourceAccess(from, to, links);
  assert.equal(renames.mock.callCount(), 1);
  for (const link of links.slice(0, 1100)) assert.equal(await approvedSource(to, link), true);
  for (const link of links.slice(1100)) assert.equal(await approvedSource(to, link), false, 'a link that was not approved is not carried');
});

test('a copy of a book without approvals opens with its links unapproved and keeps no store', async (t) => {
  const { use, open, copyStore } = await setup(t);
  use();
  assert.deepEqual(await (await open({ copy: true })).states(), { 'photo:p0': 'unapproved', 'photo:p1': 'unapproved', 'photo:p2': 'unapproved' });
  assert.deepEqual(await copyStore(), []);
});
