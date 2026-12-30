import assert from 'node:assert/strict';
import test from 'node:test';
import { askPreviewPictures, previewPictureUrl } from '../src/preview-picture';

test('thumbnail identity includes drawing inputs and output resolution, without a render-session ID', async () => {
  const identity = ['map', 0, { longitude: 17, latitude: 69 }, 2200, 1100, .5];
  const before = await previewPictureUrl('/session-one/picture/', identity);
  const revisit = await previewPictureUrl('/session-two/picture/', identity);
  assert.equal(before.split('/').at(-1), revisit.split('/').at(-1));
  assert.notEqual(await previewPictureUrl('/session-one/picture/', [...identity, 'changed']), before);
  assert.notEqual(await previewPictureUrl('/session-one/picture/', identity.with(5, 1)), before);
});

test('a page that asks for several pictures at once waits for no miss, and is sent only what it reads', async () => {
  const pictures: Record<string, string> = { '/b': 'second', '/c': 'third' }, asked: string[] = [], cut: string[] = [];
  const real = globalThis.fetch;
  globalThis.fetch = (async (url: string, { signal }: RequestInit) => {
    asked.push(url);
    signal!.addEventListener('abort', () => cut.push(url));
    if (url === '/broken') throw new TypeError('failed');
    return url in pictures ? new Response(pictures[url]) : new Response(null, { status: 404 });
  }) as typeof fetch;
  try {
    const answers = askPreviewPictures(['/a', '/b', undefined, '/broken', '/c'], new AbortController().signal);
    assert.deepEqual(asked, ['/a', '/b', '/broken', '/c'], 'before anything is read');
    assert.equal(await answers.read('/a'), undefined);
    assert.equal(await answers.read('/broken'), undefined);
    assert.equal(await (await answers.read('/b'))!.text(), 'second');
    answers.end();
    assert.deepEqual(cut, ['/c']);
    assert.equal(await answers.read('/c'), undefined);
  } finally { globalThis.fetch = real; }
});
