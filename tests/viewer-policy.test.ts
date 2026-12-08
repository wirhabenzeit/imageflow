import assert from 'node:assert/strict';
import test from 'node:test';
import { bookOfRenderId, framePolicy, isNetworkOrigin, renderId, renderIdOrigins } from '../viewer/policy';
import { mergeBookCache } from '../viewer/sync-cache';
import worker from '../viewer/worker';
import type { CommitHeader } from '../src/sync-snapshot';

// The web viewer's frame policy (viewer/policy.ts, viewer/worker.ts): which network origins a render frame may reach
// is decided by the viewer and must not be widened by template code, which runs in the frame.

const book = '64a5733a-b6f9-4a2b-906d-b6431114a8ee';
const viewer = 'https://view.example';
const render = 'https://render.example';
const env = {
  VIEWER_ORIGIN: viewer, RENDER_ORIGIN: render,
  ASSETS: { fetch: async (request: Request) => new Response(request.method === 'HEAD' ? null : 'asset ' + new URL(request.url).pathname,
    { headers: { 'Content-Type': 'text/html', 'X-Asked': request.method } }) },
};
const get = (url: string, headers: Record<string, string> = {}) => worker.fetch(new Request(url, { headers }), env);
const directive = (response: Response, name: string) =>
  (response.headers.get('Content-Security-Policy') ?? '').split('; ').find((part) => part.startsWith(name + ' '));

test('only plain https origins count as network origins', () => {
  for (const origin of ['https://tiles.example.org', 'https://a.b:8443']) assert.equal(isNetworkOrigin(origin), true, origin);
  for (const origin of ['http://tiles.example.org', 'https://tiles.example.org/', 'https://tiles.example.org/x', 'https://*.example.org',
    "https://a.example; script-src *", 'https://a.example https://b.example', 'https://A.example', 'data:', '', undefined, 3]) {
    assert.equal(isNetworkOrigin(origin), false, String(origin));
  }
});

test('a render ID carries the allowed origins and nothing else', () => {
  assert.equal(renderId(book), 'book-' + book);
  assert.deepEqual(renderIdOrigins(renderId(book)), []);
  const id = renderId(book, ['https://b.example', 'https://a.example', 'https://b.example', 'https://evil.example; script-src *']);
  assert.match(id, /^[\w-]+$/, 'the ID is one path segment');
  assert.deepEqual(renderIdOrigins(id), ['https://a.example', 'https://b.example']);
  const forged = (value: unknown) => 'book-' + book + '_' + Buffer.from(JSON.stringify(value)).toString('base64url');
  assert.equal(renderIdOrigins(forged(['https://a.example; script-src *'])), undefined);
  assert.equal(renderIdOrigins(forged('https://a.example')), undefined);
  assert.equal(renderIdOrigins('book-' + book + '_!!'), undefined);
  assert.equal(renderIdOrigins('toString'), undefined);

  // Revision-scoped render IDs keep updates from colliding in caches while preserving origin validation.
  const revId = renderId(book, ['https://a.example'], 'a1b2c3d4e5f6');
  assert.match(revId, /^[\w-]+$/);
  assert.notEqual(revId, renderId(book, ['https://a.example'], 'deadbeef1234'));
  assert.deepEqual(renderIdOrigins(revId), ['https://a.example']);
  assert.equal(bookOfRenderId(revId), 'book-' + book);
  assert.equal(renderId(book, [], 'not-hex!'), 'book-' + book);
  assert.equal(renderIdOrigins('book-' + book + '-nothex'), undefined);
});

test('a frame the viewer opens gets the origins its address names; one that navigates itself gets none', async () => {
  const id = renderId(book, ['https://tiles.example.org'], '0123456789ab');
  const opened = await get(render + '/render/' + id + '?view=present', { 'Sec-Fetch-Dest': 'iframe', 'Sec-Fetch-Site': 'same-site' });
  assert.equal(opened.status, 200);
  assert.equal(await opened.text(), 'asset /frame.html');
  assert.equal(directive(opened, 'connect-src'), "connect-src 'self' https://tiles.example.org");
  assert.equal(directive(opened, 'frame-ancestors'), 'frame-ancestors ' + viewer);
  assert.equal(directive(opened, 'sandbox'), 'sandbox allow-scripts allow-same-origin');
  const unopened: Record<string, string>[] = [{ 'Sec-Fetch-Dest': 'iframe', 'Sec-Fetch-Site': 'same-origin' }, { 'Sec-Fetch-Dest': 'document', 'Sec-Fetch-Site': 'none' },
    { 'Sec-Fetch-Dest': 'document', 'Sec-Fetch-Site': 'same-site' }, {}];
  for (const headers of unopened) {
    const response = await get(render + '/render/' + id, headers);
    assert.equal(directive(response, 'connect-src'), "connect-src 'self'", JSON.stringify(headers));
    assert.equal(directive(response, 'worker-src'), undefined, JSON.stringify(headers));
  }
  assert.equal(framePolicy([], viewer).includes('https://tiles'), false);
  assert.equal((await get(render + '/render/book-' + book + '_xx', { 'Sec-Fetch-Dest': 'iframe', 'Sec-Fetch-Site': 'same-site' })).status, 404);
});

test('each origin serves only its own pages', async () => {
  const page = await get(viewer + '/');
  assert.equal(await page.text(), 'asset /index.html');
  assert.equal(directive(page, 'frame-src')?.startsWith('frame-src ' + render), true);
  assert.equal(directive(page, 'manifest-src'), "manifest-src 'self'");
  assert.equal(directive(page, 'frame-ancestors'), "frame-ancestors 'none'");
  const manifest = await get(viewer + '/manifest.webmanifest');
  assert.equal(manifest.status, 200);
  assert.equal(manifest.headers.get('Content-Type'), 'application/manifest+json');
  for (const icon of ['/apple-touch-icon.png', '/icon-192.png', '/icon-512.png']) {
    assert.equal((await get(viewer + icon)).status, 200, viewer + icon);
  }
  const bridge = await get(render + '/bridge.html');
  assert.equal(bridge.status, 200);
  assert.equal(directive(bridge, 'img-src'), 'img-src blob:');
  assert.equal(directive(bridge, 'connect-src'), "connect-src 'self'");
  assert.equal((await get(render + '/sw.js')).status, 200);
  assert.equal((await get(viewer + '/assets/x.js')).status, 200);
  assert.equal((await get(render + '/assets/x.js')).status, 200);
  // The viewer's page on the render origin would run beside template code; the render origin's pages have no place on
  // the viewer's. What the service worker answers (/render/<id>/data) is never the Worker's to serve.
  for (const url of [render + '/', render + '/index.html', render + '/manifest.webmanifest', render + '/apple-touch-icon.png',
    render + '/icon-192.png', render + '/icon-512.png', viewer + '/bridge.html', viewer + '/sw.js', viewer + '/frame.html', render + '/frame.html',
    viewer + '/render/book-' + book, render + '/render/book-' + book + '/data', 'https://other.example/']) {
    assert.equal((await get(url)).status, 404, url);
  }
  assert.equal((await worker.fetch(new Request(viewer + '/', { method: 'POST' }), env)).status, 405);
  // A HEAD request asks the files for no body either, and still gets the page's headers.
  const head = await worker.fetch(new Request(viewer + '/', { method: 'HEAD' }), env);
  assert.equal(head.headers.get('X-Asked'), 'HEAD');
  assert.equal(directive(head, 'frame-ancestors'), "frame-ancestors 'none'");
});

const commit = (id: string, parents: string[], createdAt: string, stateDigest: string): CommitHeader => ({
  version: 2, commitId: id, bookId: book, parents, bookStateRevision: 'a'.repeat(64),
  createdAt, title: 'Book', stateDigest,
});

test('sync cache only advances the CloudKit change token when every new commit was fetched and parsed', () => {
  const c1 = commit('11111111-1111-4111-8111-111111111111', [], '2026-12-07T10:00:00.000Z', '1'.repeat(64));
  const c2 = commit('22222222-2222-4222-8222-222222222222', [c1.commitId], '2026-12-08T10:00:00.000Z', '2'.repeat(64));
  const initial = mergeBookCache(
    undefined,
    { changed: ['snapshots/c1.json', 'content/a'], deleted: [], token: 'tok-1' },
    new Map([['snapshots/c1.json', c1]]),
    true,
  );
  assert.equal(initial.cache?.token, 'tok-1');
  assert.deepEqual(initial.tips.map((t) => t.commitId), [c1.commitId]);

  // If c2 failed to fetch or parse, the stored token stays at tok-1 so the next refresh retries it.
  const missed = mergeBookCache(
    initial.cache,
    { changed: ['snapshots/c2.json'], deleted: [], token: 'tok-2' },
    new Map(),
    false,
  );
  assert.equal(missed.cache?.token, 'tok-1');
  assert.deepEqual(missed.tips.map((t) => t.commitId), [c1.commitId]);

  // Once c2 arrives cleanly, the token advances to tok-2 and tips moves to c2.
  const updated = mergeBookCache(
    missed.cache,
    { changed: ['snapshots/c2.json'], deleted: [], token: 'tok-2' },
    new Map([['snapshots/c2.json', c2]]),
    true,
  );
  assert.equal(updated.cache?.token, 'tok-2');
  assert.deepEqual(updated.tips.map((t) => t.commitId), [c2.commitId]);
});
