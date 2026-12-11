import assert from 'node:assert/strict';
import test from 'node:test';
import { projectSummary } from '../desktop/project';
import type { OpenProject } from '../desktop/project';
import type { ProjectPhoto } from '../desktop/photos';
import { photoPreviewUrl, renderOrigin } from '../src/desktop';
import { orientedSource } from '../src/spread';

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

test('projectSummary addresses photos by rendition key so URLs stay stable across edits', () => {
  const book = fakeBook([['coast', keyA]]);
  const first = projectSummary(book, '11111111-1111-1111-1111-111111111111');
  const second = projectSummary(book, '22222222-2222-2222-2222-222222222222');
  assert.equal(first.photos.coast, renderOrigin + '/render/' + keyA + '/thumb/coast');
  assert.equal(second.photos.coast, first.photos.coast);

  const updated = fakeBook([['coast', keyB]]);
  const third = projectSummary(updated, '33333333-3333-3333-3333-333333333333');
  assert.equal(third.photos.coast, renderOrigin + '/render/' + keyB + '/thumb/coast');
  assert.notEqual(third.photos.coast, first.photos.coast);
});

test('projectSummary falls back to the render session ID for non-hash keys', () => {
  const book = fakeBook([['coast', 'short-key']]);
  const summary = projectSummary(book, '11111111-1111-1111-1111-111111111111');
  assert.equal(summary.photos.coast, renderOrigin + '/render/11111111-1111-1111-1111-111111111111/thumb/coast');
});

test('photoPreviewUrl preserves the photo rendition key and composes with orientedSource', () => {
  const summary = projectSummary(fakeBook([['coast', keyA]]), '11111111-1111-1111-1111-111111111111');
  const preview = photoPreviewUrl(summary, 'coast');
  assert.equal(preview, renderOrigin + '/render/' + keyA + '/photo/coast');
  assert.equal(orientedSource(preview, { rotation: 90, mirror: true }), renderOrigin + '/render/' + keyA + '/turned/90m/photo/coast');
  assert.equal(photoPreviewUrl(summary, 'missing'), renderOrigin + '/render/11111111-1111-1111-1111-111111111111/photo/missing');
});
