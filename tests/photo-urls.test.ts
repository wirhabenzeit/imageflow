import assert from 'node:assert/strict';
import test from 'node:test';
import { resolveKeyedPhoto } from '../desktop/photo-route';
import type { PhotoScopes } from '../desktop/photo-route';
import { projectSummary } from '../desktop/project';
import type { OpenProject } from '../desktop/project';
import type { ProjectPhoto } from '../desktop/photos';
import { photoPreviewUrl, renderOrigin } from '../src/desktop';
import { orientedSource } from '../src/spread';
import type { Orientation } from '../src/spread';

const scopeA = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const scopeB = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
const keyA = 'a'.repeat(64);
const keyB = 'b'.repeat(64);

function fakeBook(photos: [string, string][]): OpenProject {
  return {
    folder: '/tmp/Book.imageflow',
    project: { schemaVersion: 1, title: 'Test', template: { id: 'starter', version: '1.0.0' }, params: {}, spreads: [], texts: {}, files: {} },
    photoIndex: Object.fromEntries(photos.map(([id]) => [id, { path: 'photos/' + id + '.jpg' }])),
    photos: new Map<string, ProjectPhoto>(photos.map(([id, key]) => [id, {
      width: 1200, height: 800, original: '/tmp/' + id + '.jpg', cache: '/tmp/cache', key, alpha: false, passthrough: true,
    }])),
    texts: {},
    files: {},
    assets: { files: new Map(), urls: {}, pictureScopes: {} },
    manifests: { 'project.json': Buffer.from('{}'), 'photos.json': Buffer.from('{}') },
    readOnly: false,
    cache: '/tmp/cache',
  };
}

test('projectSummary addresses photos by document scope, reload epoch, and rendition key', () => {
  const book = fakeBook([['coast', keyA]]);
  const first = projectSummary(book, '11111111-1111-1111-1111-111111111111', { scope: scopeA, epoch: 0 });
  const second = projectSummary(book, '22222222-2222-2222-2222-222222222222', { scope: scopeA, epoch: 0 });
  assert.equal(first.photos.coast, renderOrigin + '/render/photos/' + scopeA + '/0-' + keyA + '/thumb/coast');
  assert.equal(second.photos.coast, first.photos.coast);

  // Reload / Retry increments epoch so failed thumbnails are fetched again even when the file did not change.
  const retried = projectSummary(book, '33333333-3333-3333-3333-333333333333', { scope: scopeA, epoch: 1 });
  assert.equal(retried.photos.coast, renderOrigin + '/render/photos/' + scopeA + '/1-' + keyA + '/thumb/coast');
  assert.notEqual(retried.photos.coast, first.photos.coast);

  // Replacing the photo file changes its rendition key and URL.
  const updated = projectSummary(fakeBook([['coast', keyB]]), '44444444-4444-4444-4444-444444444444', { scope: scopeA, epoch: 0 });
  assert.equal(updated.photos.coast, renderOrigin + '/render/photos/' + scopeA + '/0-' + keyB + '/thumb/coast');
  assert.notEqual(updated.photos.coast, first.photos.coast);
});

test('projectSummary falls back to the render session ID without a valid scope or hash key', () => {
  const short = projectSummary(fakeBook([['coast', 'short-key']]), '11111111-1111-1111-1111-111111111111', { scope: scopeA, epoch: 0 });
  assert.equal(short.photos.coast, renderOrigin + '/render/11111111-1111-1111-1111-111111111111/thumb/coast');
  const unscoped = projectSummary(fakeBook([['coast', keyA]]), '11111111-1111-1111-1111-111111111111');
  assert.equal(unscoped.photos.coast, renderOrigin + '/render/11111111-1111-1111-1111-111111111111/thumb/coast');
});

test('photoPreviewUrl preserves the scoped rendition key and composes with orientedSource', () => {
  const summary = projectSummary(fakeBook([['trip_01-hero', keyA]]), '11111111-1111-1111-1111-111111111111', { scope: scopeA, epoch: 2 });
  const preview = photoPreviewUrl(summary, 'trip_01-hero');
  assert.equal(preview, renderOrigin + '/render/photos/' + scopeA + '/2-' + keyA + '/photo/trip_01-hero');
  assert.equal(orientedSource(preview, { rotation: 90, mirror: true }),
    renderOrigin + '/render/photos/' + scopeA + '/2-' + keyA + '/turned/90m/photo/trip_01-hero');
  assert.equal(photoPreviewUrl(summary, 'missing'), renderOrigin + '/render/11111111-1111-1111-1111-111111111111/photo/missing');
});

test('resolveKeyedPhoto serves thumbnails, previews, and turned previews and isolates open books', async () => {
  const bookA = fakeBook([['trip_01-hero', keyA]]);
  const bookB = fakeBook([['other_photo', keyB]]);
  const scopes: PhotoScopes = new Map([
    [scopeA, (id, key) => { const p = bookA.photos.get(id); return p?.key === key ? p : undefined; }],
    [scopeB, (id, key) => { const p = bookB.photos.get(id); return p?.key === key ? p : undefined; }],
  ]);

  const served: { original: string; rendition: 'thumb' | 'preview'; priority: 0 | 1; orientation: Orientation }[] = [];
  const serve = async (photo: ProjectPhoto, rendition: 'thumb' | 'preview', priority: 0 | 1, orientation: Orientation) => {
    served.push({ original: photo.original, rendition, priority, orientation });
    return new Response('ok', { status: 200 });
  };
  const request = (url: string) => resolveKeyedPhoto(new URL(url).pathname, scopes, serve);

  const summaryA = projectSummary(bookA, '11111111-1111-1111-1111-111111111111', { scope: scopeA, epoch: 0 });
  const thumbUrl = summaryA.photos['trip_01-hero'];
  const previewUrl = photoPreviewUrl(summaryA, 'trip_01-hero');
  const turnedPreviewUrl = orientedSource(previewUrl, { rotation: 90, mirror: true });
  const turnedThumbUrl = orientedSource(thumbUrl, { rotation: 270 });

  assert.equal((await request(thumbUrl))?.status, 200);
  assert.equal((await request(previewUrl))?.status, 200);
  assert.equal((await request(turnedPreviewUrl))?.status, 200);
  assert.equal((await request(turnedThumbUrl))?.status, 200);
  assert.deepEqual(served, [
    { original: '/tmp/trip_01-hero.jpg', rendition: 'thumb', priority: 1, orientation: { rotation: 0, mirror: false } },
    { original: '/tmp/trip_01-hero.jpg', rendition: 'preview', priority: 0, orientation: { rotation: 0, mirror: false } },
    { original: '/tmp/trip_01-hero.jpg', rendition: 'preview', priority: 0, orientation: { rotation: 90, mirror: true } },
    { original: '/tmp/trip_01-hero.jpg', rendition: 'thumb', priority: 1, orientation: { rotation: 270, mirror: false } },
  ]);

  // Reloaded epoch URL resolves cleanly through the same scope.
  const retriedUrl = projectSummary(bookA, '22222222-2222-2222-2222-222222222222', { scope: scopeA, epoch: 1 }).photos['trip_01-hero'];
  assert.equal((await request(retriedUrl))?.status, 200);

  // Cross-book isolation: Book A's scope cannot read Book B's photo even with Book B's valid photo ID and key.
  assert.equal((await request(renderOrigin + '/render/photos/' + scopeA + '/0-' + keyB + '/thumb/other_photo'))?.status, 404);
  // Mismatched key, invalid orientation, and closed book all return 404.
  assert.equal((await request(renderOrigin + '/render/photos/' + scopeA + '/0-' + keyB + '/thumb/trip_01-hero'))?.status, 404);
  assert.equal((await request(renderOrigin + '/render/photos/' + scopeA + '/0-' + keyA + '/turned/45/photo/trip_01-hero'))?.status, 404);
  scopes.delete(scopeA);
  assert.equal((await request(thumbUrl))?.status, 404);

  // Non-scoped render session URLs return undefined so serve() falls through to the session handler.
  assert.equal(await request(renderOrigin + '/render/11111111-1111-1111-1111-111111111111/photo/trip_01-hero'), undefined);
});
