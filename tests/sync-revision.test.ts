import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { computeBookStateRevision } from '../src/book-revision';
import { photoIndexSchema, projectSchema, withBookFormat } from '../src/project';
import type { PhotoIndex, Project } from '../src/project';
import { mergeBookStates } from '../src/sync-merge';
import { portableManifests, projectManifests, verifiedStateRevision } from '../src/sync-snapshot';
import type { StateBlob } from '../src/sync-snapshot';
import { registerLocatorKind } from '../src/source-locator';
import type { LocatorKind } from '../src/source-locator';

/*
 * One book state has one revision on every path a sync takes it along (the Portugal book, 1 Dec): what a save writes and
 * a Mac reads back, the snapshot a push sends, what a pull writes on another Mac, and a merge commit and what applying
 * it writes. A path that derives a field differently (the format, which `withBookFormat` counts from the photo index
 * and `projectSchema` does not) leaves a commit no Mac can take. Every kind of source, at every book format.
 */
const schemas = { project: projectSchema, photos: photoIndexSchema };
// A photo on a server every Mac reads itself (reach `online`), which no build has yet: its locator syncs whole.
type OnlineLocator = { provider: 'online'; url: string; name?: string };
const onlineLocator: LocatorKind<OnlineLocator> = {
  provider: 'online',
  reach: 'online',
  fields: ['online'],
  read: (entry) => {
    const value = entry.online as Partial<OnlineLocator> | undefined;
    return typeof value?.url === 'string' ? { provider: 'online', url: value.url, ...(value.name ? { name: value.name } : {}) } : undefined;
  },
  write: ({ provider: _provider, ...online }) => ({ online }),
  portable: ({ url }) => ({ online: { url } }),
  shared: (locator) => locator,
  adopt: (shared) => shared,
  key: ({ url }) => url,
  name: ({ name }) => name,
};
const plain = <T>(value: T): T => JSON.parse(JSON.stringify(value));
const content = { 'template/index.tsx': 'a'.repeat(64) };
const books = ['sample/starter', 'sample/calendar', 'sample/typography', 'tests/fixtures/field-notes', 'tests/fixtures/spread-starter'];
const sources: Record<string, unknown> = {
  owned: { path: 'photos/extra.jpg' },
  linked: { path: '/Volumes/Disk/extra.jpg', linked: true },
  lightroom: { lightroom: { catalog: 'D44F56A2-6890-40E9-A731-C3AC6EBCCC55', uuid: '8C99A2A9-17F1-46AC-8404-FB5C05A9E1ED', name: 'extra.ARW' } },
  online: { online: { url: 'https://photos.example/albums/7/harbour', name: 'harbour.jpg' } },
  applePhotos: { photos: { cloud: '4B66B535-684D-48C1-9387-CCECA57B5EE6:001:Ad2q9', local: '4BC793A6-43C4-49BE-8011-C846D1EFBE68/L0/001', name: 'IMG_1.HEIC' } },
};
type Raw = { spreads: { definition: string; params: Record<string, unknown>; pages?: unknown; split?: boolean }[]; cover?: unknown; texts?: Record<string, unknown> };
const shapes: Record<string, (project: Raw) => void> = {
  plain: () => {},
  cover: (project) => { project.cover ??= { definition: project.spreads[0].definition, params: {}, boxes: {}, elements: {} }; },
  pages: (project) => {
    project.spreads[0].pages = { left: { definition: project.spreads[0].definition, params: {}, boxes: {}, elements: {} } };
    project.spreads[0].split = true;
  },
  turned: (project) => {
    project.spreads[0].pages = { right: { definition: project.spreads[0].definition, params: {}, boxes: { turned: { photo: 'extra', rotation: 270 } }, elements: {} } };
  },
  linkedText: (project) => { project.texts = { ...project.texts, notes: { path: '/Users/someone/notes.md', linked: true } }; },
};
const revisionOf = (project: unknown, photos: unknown) =>
  computeBookStateRevision({ project: projectSchema.parse(project), photos: photoIndexSchema.parse(photos), contentDigests: content });
/** What a Mac writes when it takes a snapshot: its own paths for what is linked here, in the format a save writes. */
const written = (blob: StateBlob, here: { project: Project; photos: PhotoIndex }) => {
  const projected = projectManifests(blob, here);
  const photos = photoIndexSchema.parse(projected.photos);
  return { project: plain(withBookFormat(projectSchema.parse(projected.project), photos)), photos: plain(photos) };
};

test('a book state has one revision on every path a sync takes it along, for every kind of source and book format', async (t) => {
  t.after(registerLocatorKind(onlineLocator));
  let checked = 0;
  for (const folder of books) {
    for (const [kind, entry] of Object.entries(sources)) {
      for (const [shape, change] of Object.entries(shapes)) {
        const name = folder + ' with a ' + kind + ' photo, ' + shape;
        const project = JSON.parse(readFileSync(folder + '/project.json', 'utf8')) as Raw;
        const photos = { ...JSON.parse(readFileSync(folder + '/photos.json', 'utf8')), extra: entry };
        change(project);
        // As saved, and as read back.
        const saved = { project: plain(withBookFormat(projectSchema.parse(project), photoIndexSchema.parse(photos))), photos: plain(photoIndexSchema.parse(photos)) };
        const here = { project: projectSchema.parse(saved.project), photos: photoIndexSchema.parse(saved.photos) };
        const revision = await computeBookStateRevision({ ...here, contentDigests: content });

        // Push: the snapshot verifies by the revision it was sent with.
        const blob = { ...plain(portableManifests(here.project, here.photos)), content } as unknown as StateBlob;
        assert.equal(await verifiedStateRevision(blob, { bookStateRevision: revision }, schemas), revision, 'push: ' + name);
        // Pull on another Mac, whose linked text lives elsewhere.
        const there = { project: { ...here.project, texts: Object.fromEntries(Object.entries(here.project.texts).map(([id, reference]) =>
          [id, typeof reference === 'object' && 'linked' in reference ? { ...reference, path: '/Elsewhere/' + id } : reference])) }, photos: here.photos } as typeof here;
        const pulled = written(blob, there);
        assert.equal(await revisionOf(pulled.project, pulled.photos), revision, 'pull: ' + name);

        // Merge: each side changes a spread and the other Mac adds a photo of the same kind.
        const local = plain(blob), remote = plain(blob);
        (local.project as Raw).spreads[0].params = { ...(local.project as Raw).spreads[0].params, here: 1 };
        (remote.project as Raw).spreads.at(-1)!.params = { ...(remote.project as Raw).spreads.at(-1)!.params, there: 1 };
        (remote.photos as Record<string, unknown>).another = entry;
        const merged = mergeBookStates({ base: { project: blob.project, photos: blob.photos, content }, local: { project: local.project, photos: local.photos, content },
          remote: { project: remote.project, photos: remote.photos, content }, texts: {}, prefer: 'remote' });
        assert.ok(merged.ok, 'merge: ' + name);
        const mergedRevision = await computeBookStateRevision({ project: merged.project, photos: merged.photos, contentDigests: content });
        const mergedBlob = { ...plain(portableManifests(merged.project, merged.photos)), content } as unknown as StateBlob;
        assert.equal(await verifiedStateRevision(mergedBlob, { bookStateRevision: mergedRevision }, schemas), mergedRevision, 'merge commit: ' + name);
        const applied = written(mergedBlob, there);
        assert.equal(await revisionOf(applied.project, applied.photos), mergedRevision, 'merge applied: ' + name);
        checked++;
      }
    }
  }
  assert.equal(checked, books.length * Object.keys(sources).length * Object.keys(shapes).length, 'every book takes every source and shape');
});
