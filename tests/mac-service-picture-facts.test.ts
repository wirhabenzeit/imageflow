import assert from 'node:assert/strict';
import { cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import sharp from 'sharp';
import { AssetFacts, readAssetFacts } from '../desktop/asset-facts';
import { providePhotosLibrary } from '../desktop/photos-library';
import { copySample } from '../desktop/sample-book.mjs';
import { createNodeBackend } from '../mac/service/backend';
import type { JobEvent } from '../mac/service/backend';
import type { AssetFact } from '../src/asset-facts';
import { canonicalJsonIndented } from '../src/canonical-json';
import { lightroomLocator } from '../src/source-locator';
import { catalogId, FakeLightroom, uuid } from './lightroom-fake';

// What a launch fetches from Lightroom again, of a book the app edits itself: the document service hands the app what it
// learned of the pictures (`photoFacts`), the app writes it into `assets-meta.json`, and the next launch finds it there.
// The app's part is played here: mac/checks/picture-facts.mjs has the app itself write the file.
//
// With IMAGEFLOW_REAL_BOOK=<book> the launches are of a copy of that book's data files, and their numbers are printed.
providePhotosLibrary(null);
const real = process.env.IMAGEFLOW_REAL_BOOK;
const count = 12, edited = real ? 50 : 3;

/** Lightroom with the photos of a book: each at the revision the book has recorded for it, until it is edited. */
class Catalog extends FakeLightroom {
  readonly recorded = new Map<string, AssetFact['revisions']>();
  override revision(id: string) { return this.recorded.get(id)?.revision ?? super.revision(id); }
  override developHash(id: string) { return this.recorded.get(id)?.contentRevision ?? super.developHash(id); }
  develop(id: string) { this.recorded.delete(id); this.edit(id, { develop: { Exposure2012: Math.random() }, color: '#204060' }); }
}

test('a picture is fetched from Lightroom once, and again only after an edit of it', async (t) => {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-picture-facts-')));
  t.after(() => rm(work, { recursive: true, force: true }));
  const folder = join(work, 'Book.imageflow'), stores = { empty: join(work, 'empty'), recorded: join(work, 'recorded') };
  const manifest = async (name: string) => JSON.parse(await readFile(join(folder, name), 'utf8'));
  if (real) {
    await mkdir(folder);
    for (const name of ['project.json', 'photos.json', 'assets-meta.json', 'template']) await cp(join(real, name), join(folder, name), { recursive: true });
  } else {
    await copySample(resolve('sample/starter'), folder);
    const photos = await manifest('photos.json'), project = await manifest('project.json');
    // One sheet holds pictures of Lightroom, so what is drawn again shows.
    const ids = Array.from({ length: count }, (_, index) => 'lr' + index);
    ids.forEach((id, index) => { photos[id] = lightroomLocator.write({ provider: 'lightroom', catalog: catalogId, uuid: uuid(index), name: 'DSC_' + index + '.ARW' }); });
    const box = project.spreads.flatMap((spread: any) => Object.values(spread.boxes ?? {})).find((box: any) => box?.photo) as any;
    box.photo = ids[0];
    await writeFile(join(folder, 'photos.json'), JSON.stringify(photos));
    await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  }
  const entries = Object.entries(await manifest('photos.json') as Record<string, any>).filter(([, entry]) => entry.lightroom);
  const original = await readAssetFacts(folder);

  /** One launch: Lightroom connects after the book is open. Counts the pictures it was asked for and the reloads. */
  async function launch(name: string, userData: string, change: (lightroom: Catalog) => void = () => {}) {
    const templates = { info: () => Promise.reject(new Error('No template here.')), defaults: () => Promise.reject(new Error('No template here.')), titles: async () => ({}), close: async () => {} };
    const lightroom = new Catalog(join(userData, 'lightroom-bridge.json'), '1.3.1');
    entries.forEach(([id, { lightroom: own }], index) => {
      const fact = original[id];
      lightroom.catalog = { id: own.catalog, name: 'Photos.lrcat' };
      lightroom.add(index);
      const photo = { ...lightroom.photos.get(uuid(index))!, develop: { Exposure2012: 0, of: id }, color: '#' + (0x101010 + index * 4099).toString(16).slice(0, 6), ...(fact ? { width: fact.width, height: fact.height, fileName: String(fact.extra?.fileName ?? ''),
        captured: fact.captured && fact.captured.dateTime + (fact.captured.offset ?? ''), camera: fact.camera ?? {}, gps: fact.location } : {}) };
      lightroom.photos.delete(uuid(index));
      lightroom.photos.set(own.uuid, photo);
      if (fact) lightroom.recorded.set(own.uuid, fact.revisions);
    });
    for (const id of developed) lightroom.develop(id);
    change(lightroom);
    const backend = await createNodeBackend({ userData, follow: { folder }, templates });
    const began = Date.now(), events: (JobEvent & { at: number })[] = [];
    let quiet = Date.now(), handed = 0;
    const writes: Promise<void>[] = [];
    backend.setJobListener((event) => {
      events.push({ ...event, at: Date.now() - began });
      quiet = Date.now();
      if (event.kind !== 'photoFacts') return;
      handed += Object.keys(event.facts).length;
      // As BookSession.record does.
      const before = writes.at(-1);
      writes.push((async () => {
        await before;
        const meta = await manifest('assets-meta.json').catch(() => ({ version: 1, assets: {} }));
        await writeFile(join(folder, 'assets-meta.json'), canonicalJsonIndented({ ...meta, assets: { ...meta.assets, ...event.facts } }) + '\n');
      })());
    });
    try {
      await lightroom.connect();
      // Done when Lightroom has answered and nothing has happened for longer than any reload waits.
      const answered = () => lightroom.jobs.some(({ type }) => type === 'metadata');
      while (!answered() || Date.now() - quiet < 1500 || events.filter(({ kind }) => kind === 'previewProgress').at(-1)?.kind === 'previewProgress' && (events.filter(({ kind }) => kind === 'previewProgress').at(-1) as any).total !== undefined) {
        assert.ok(Date.now() - began < 90_000, name + ' did not end');
        await new Promise((done) => setTimeout(done, 50));
      }
    } finally { await lightroom.quit(true); await backend.close(); await Promise.all(writes); }
    const reloads = events.filter((event) => event.kind === 'bookChanged' && 'value' in event.change) as (Extract<JobEvent, { kind: 'bookChanged' }> & { at: number })[];
    const fetched = lightroom.jobs.filter(({ type }) => type === 'thumbnails' || type === 'render').reduce((sum, job) => sum + ((job.photos ?? job.uuids) as unknown[]).length, 0);
    const result = { fetched, reloads: reloads.length, redraw: reloads.map(({ redraw }) => redraw ? redraw.length : 'all'), last: reloads.at(-1)?.at, handed };
    if (real) console.log(name.padEnd(36), JSON.stringify(result));
    return result;
  }

  const developed = new Set<string>();
  const develop = () => { for (const [, { lightroom: own }] of entries.slice(0, edited)) developed.add(own.uuid); };
  const all = entries.length;
  if (real) {
    // The store as this Mac has it after the book was made: a preview under each recorded digest.
    const proxies = join(stores.recorded, 'Cache/proxies');
    const picture = await sharp({ create: { width: 300, height: 200, channels: 3, background: '#567' } }).jpeg().toBuffer();
    await mkdir(proxies, { recursive: true });
    for (const [id] of entries) await writeFile(join(proxies, original[id].digest + '-preview-v1.jpg'), picture);
    const kept = await readFile(join(folder, 'assets-meta.json'));
    const nothing = await launch('Store holds the recorded previews', stores.recorded);
    assert.equal(nothing.fetched, 0);
    await writeFile(join(folder, 'assets-meta.json'), kept);
  }
  assert.equal((await launch('Empty store', stores.empty)).fetched, all);
  const second = await launch('Same store, next launch', stores.empty);
  assert.equal(second.fetched, 0, 'what the first launch learned was kept');
  assert.equal(second.handed, 0, 'nothing new was learned');
  // The book is read again as its photos can be reached now, and no sheet is drawn for that.
  assert.deepEqual(second.redraw, second.redraw.map(() => 0));
  // An edit in Lightroom while the book was closed is no secret to the recorded facts.
  develop();
  const after = await launch(edited + ' pictures edited', stores.empty);
  assert.equal(after.fetched, edited);
  assert.equal((await launch('Same, next launch', stores.empty)).fetched, 0);
  const facts = await readAssetFacts(folder);
  for (const [id] of entries) assert.ok(facts[id]?.revisions, id);
  assert.equal(AssetFacts.registered(folder), false);
});
