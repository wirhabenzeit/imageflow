import assert from 'node:assert/strict';
import test from 'node:test';
import { keyedPhotoRendition, parseKeyedPhotoPath, resolveKeyedPhoto } from '../desktop/photo-route';
import type { PhotoScopes } from '../desktop/photo-route';
import { renderData } from '../desktop/project';
import type { OpenProject } from '../desktop/project';
import { renderOrigin } from '../src/desktop';
import { orientedSource } from '../src/spread';
import type { Orientation } from '../src/spread';
import type { RenderProject } from '../src/project';
import { canReuseRender } from '../src/revision-reuse';

const scope = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
const keyA = 'a'.repeat(64);
const keyB = 'b'.repeat(64);

function fakeBook(): OpenProject {
  return {
    folder: '/tmp/Book.imageflow',
    templateHash: 'c'.repeat(64),
    project: { schemaVersion: 1, title: 'Test', template: { id: 'starter', version: '1.0.0' }, params: {}, spreads: [], texts: {}, files: {} },
    photoIndex: { coast: { path: 'photos/coast.jpg' } },
    photos: new Map([['coast', {
      width: 1200, height: 800, original: '/tmp/coast.jpg', cache: '/tmp/cache', key: keyA, alpha: false, passthrough: true,
    }]]),
    texts: {},
    files: {},
    assets: { files: new Map(), urls: {}, pictureScopes: {} },
    manifests: { 'project.json': Buffer.from('{}'), 'photos.json': Buffer.from('{}') },
    readOnly: false,
    cache: '/tmp/cache',
  };
}

function book(overrides: Partial<RenderProject> = {}): RenderProject {
  return {
    mode: 'edit',
    project: { schemaVersion: 1, title: 'Test', template: { id: 'starter', version: '1' }, format: 'book', params: {}, spreads: [], texts: {}, files: {} },
    photos: {}, texts: {}, files: {},
    network: ['https://tiles.example', 'https://fonts.example'],
    template: { script: renderOrigin + '/render/' + 'c'.repeat(64) + '/template/template.js', hash: 'c'.repeat(64), assets: {} },
    ...overrides,
  } as RenderProject;
}

test('canReuseRender keeps frames for ordinary edits and resets on template, permission, format or mode changes', () => {
  const first = book();
  const next = book({ project: { ...first.project, spreads: [] } });
  assert.equal(canReuseRender(first, next), true, 'ordinary project edits reuse the frame');
  assert.equal(canReuseRender(first, book({ network: [...first.network!].reverse() })), true, 'permission order does not matter');

  assert.equal(canReuseRender(first, book({ template: { ...first.template, hash: 'd'.repeat(64) } })), false, 'template bundle changes');
  assert.equal(canReuseRender(first, book({ template: { script: first.template.script, assets: { 'assets/a.png': '/x' } } })), false,
    'an unhashed template bundle compares its descriptor');
  assert.equal(canReuseRender(first, book({ network: [...first.network!, 'https://other.example'] })), false, 'permissions change');
  assert.equal(canReuseRender(first, book({ project: { ...first.project, format: 'other' } })), false, 'print format changes');
  assert.equal(canReuseRender(first, book({ project: { ...first.project, template: { id: 'other', version: '1' } } })), false, 'book template changes');
  assert.equal(canReuseRender(first, book({ mode: 'export' })), false, 'exports never reuse an editor frame');
  assert.equal(canReuseRender(undefined, next), false);
});

test('renderData addresses editor photos by stable rendition key across revisions and keeps other sessions session-scoped', async () => {
  const dataA = renderData(fakeBook(), '11111111-1111-1111-1111-111111111111', 'edit', ['https://tiles.example'], renderOrigin, { scope, epoch: 0 });
  const dataB = renderData(fakeBook(), '22222222-2222-2222-2222-222222222222', 'edit', ['https://tiles.example'], renderOrigin, { scope, epoch: 0 });
  assert.equal(dataA.photos.coast.src, renderOrigin + '/render/photos/' + scope + '/0-' + keyA + '/photo/coast');
  assert.equal(dataB.photos.coast.src, dataA.photos.coast.src, 'unchanged photos keep their URL across revisions');
  assert.equal(orientedSource(dataA.photos.coast.src, { rotation: 90, mirror: true }),
    renderOrigin + '/render/photos/' + scope + '/0-' + keyA + '/turned/90m/photo/coast');
  assert.equal(dataA.photos.coast.src.replace('/photo/', '/proof-photo/'),
    renderOrigin + '/render/photos/' + scope + '/0-' + keyA + '/proof-photo/coast');

  const changed = fakeBook();
  changed.photos.get('coast')!.key = keyB;
  const dataC = renderData(changed, '33333333-3333-3333-3333-333333333333', 'edit', undefined, renderOrigin, { scope, epoch: 0 });
  assert.notEqual(dataC.photos.coast.src, dataA.photos.coast.src, 'a replaced photo gets a new URL');
  assert.equal(renderData(fakeBook(), '44444444-4444-4444-4444-444444444444', 'export').photos.coast.src,
    renderOrigin + '/render/44444444-4444-4444-4444-444444444444/photo/coast');
});

test('keyed photo routes cover thumbnails, proof photos with export width, and turned images', async () => {
  const parsed = parseKeyedPhotoPath('/render/photos/' + scope + '/2-' + keyA + '/turned/180m/proof-photo/coast/2048');
  assert.deepEqual(parsed, {
    scope, epoch: 2, key: keyA, kind: 'proof-photo', photoId: 'coast', width: 2048, orientation: { rotation: 180, mirror: true },
  });
  assert.equal(keyedPhotoRendition(parseKeyedPhotoPath('/render/photos/' + scope + '/0-' + keyA + '/thumb/coast')!.kind), 'thumb');
  assert.equal(keyedPhotoRendition(parseKeyedPhotoPath('/render/photos/' + scope + '/0-' + keyA + '/photo/coast')!.kind), 'preview');

  const photo = fakeBook().photos.get('coast')!;
  const scopes: PhotoScopes = new Map([[scope, (id, key) => id === 'coast' && key === keyA ? photo : undefined]]);
  const served: { rendition: string; priority: number; orientation: Orientation; width?: number }[] = [];
  const request = (path: string) => resolveKeyedPhoto(path, scopes, async (_photo, rendition, priority, orientation, width) => {
    served.push({ rendition, priority, orientation, ...(width === undefined ? {} : { width }) });
    return new Response('ok', { status: 200 });
  });
  await request('/render/photos/' + scope + '/0-' + keyA + '/proof-photo/coast/1024');
  await request('/render/photos/' + scope + '/0-' + keyA + '/turned/90/photo/coast');
  assert.deepEqual(served, [
    { rendition: 'export', priority: 1, orientation: { rotation: 0, mirror: false }, width: 1024 },
    { rendition: 'preview', priority: 0, orientation: { rotation: 90, mirror: false } },
  ]);
});
