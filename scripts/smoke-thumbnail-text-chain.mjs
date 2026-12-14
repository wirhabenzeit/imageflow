import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';

// A thumbnail capture mounts the spreads a text runs on to so the text breaks where the canvas breaks it, but draws
// only the requested sheets. A picture on such a spread waits for its spread to be shown, so the capture must not wait
// for it (it hung until the render timed out), and the reused capture window must take the next batch after hiding
// those spreads (removing them broke React's next render).
const root = fileURLToPath(new URL('../', import.meta.url));
await mkdir(join(root, '.build'), { recursive: true });
const work = await mkdtemp(join(root, '.build', 'thumbnail-text-chain-'));
const folder = join(work, 'Chain.imageflow');
await mkdir(join(folder, 'template'), { recursive: true });
await mkdir(join(folder, 'texts'), { recursive: true });
await writeFile(join(folder, 'template/index.tsx'), `import { box, defineTemplate, mm, printFormat, RenderedImage, Spread } from 'imageflow';
const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#284d43"/></svg>';
export default defineTemplate({ id: 'chain', version: '1', label: 'Chain', contract: 1,
  format: printFormat({ label: 'Chain', trim: { width: mm(100), height: mm(100) }, bleed: { all: mm(3), binding: mm(0) }, safe: mm(5),
    ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } }),
  parameters: {},
  spreads: ({ spread }) => ({
    text: spread({ label: 'Text', boxes: { body: box.markdown('Story', { flowOrder: 1 }) },
      render: (ctx) => <Spread><ctx.MarkdownBox id="body" rects={[ctx.geometry.page('left', 'safe')]} /></Spread> }),
    map: spread({ label: 'Text and map', boxes: { body: box.markdown('Story', { flowOrder: 1 }) },
      render: (ctx) => <Spread>
        <ctx.MarkdownBox id="body" rects={[ctx.geometry.page('left', 'safe')]} />
        <RenderedImage label="Map" inputs={{}} style={{ position: 'absolute', left: '120mm', top: '20mm', width: '60mm', height: '60mm' }}
          draw={async () => new Blob([svg], { type: 'image/svg+xml' })} />
      </Spread> }),
  }),
});
`);
const sentence = 'We left the yurt before sunrise and followed the stream up into the cold light of the valley. ';
await writeFile(join(folder, 'texts/story.md'), Array.from({ length: 12 }, () => sentence.repeat(6)).join('\n\n') + '\n');
await writeFile(join(folder, 'photos.json'), '{}\n');
await writeFile(join(folder, 'project.json'), JSON.stringify({
  schemaVersion: 1, title: 'Chain', template: { id: 'chain', version: '1' }, params: {}, texts: { story: 'texts/story.md' },
  spreads: [{ id: 'first', definition: 'text', params: {}, boxes: { body: { text: 'story' } } },
    { id: 'second', definition: 'map', params: {}, boxes: { body: { text: 'story' } } }],
}, null, 2));

const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const page = await testBook(app, folder);
  await page.locator('.canvas-live-frame[data-current][data-ready]').waitFor();
  // The second spread continues the text of the first, and its map draws when selected in the live sheet.
  await page.locator('.spread-thumb[data-spread="second"]').click();
  await page.locator('.canvas iframe.canvas-live-frame[data-spread="second"][data-current][data-ready]').waitFor();
  const frame = page.frameLocator('.canvas iframe.canvas-live-frame[data-spread="second"][data-current][data-ready]');
  await frame.locator('.if-rendered-image[data-rendered="ready"]').waitFor();
  // The Sidebar's own captures share the job this test's captures use, and a new one cancels the last: let them finish.
  await page.waitForFunction(() => [...document.querySelectorAll('.artwork-list .spread-thumb img')].filter((img) => img.naturalWidth).length === 2);
  await page.waitForFunction(() => [...document.querySelectorAll('main.canvas .canvas-sheet img.artwork-preview-image')].filter((img) => img.naturalWidth).length === 2);
  const capture = (kind, ids) => page.evaluate(async ({ kind, ids }) => {
    const project = (await window.imageflow.currentProject()).value.id;
    const started = Date.now();
    for (;;) {
      const call = kind === 'canvas' ? window.imageflow.canvasArtwork(project, ids, 900) : window.imageflow.thumbnailArtwork(project, ids);
      const result = await Promise.race([call, new Promise((resolve) => setTimeout(() => resolve('timeout'), 20_000))]);
      if (result && typeof result === 'object' && 'stale' in result && Date.now() - started < 20_000) continue;
      if (result && typeof result === 'object' && 'stale' in result) return 'stale';
      if (result === 'timeout' || !result) return result;
      const artwork = kind === 'canvas' ? result.artwork : result;
      return { ids: artwork.map(({ id }) => id), bytes: artwork.map(({ bytes }) => bytes.length) };
    }
  }, { kind, ids });
  // Twice per surface: the second batch reuses the window the first left with the continuation's spread mounted.
  for (const kind of ['thumbs', 'canvas']) {
    for (const round of [1, 2]) {
      const result = await capture(kind, ['first']);
      assert.notEqual(result, 'timeout', kind + ' round ' + round + ': the capture waits for a picture on a spread it does not show');
      assert.ok(result, kind + ' round ' + round + ': the capture failed');
      assert.deepEqual(result.ids, ['first']);
      assert.ok(result.bytes[0] > 0);
    }
    // The spread with the map, on its own and together with the first, still captures.
    const both = await capture(kind, ['first', 'second']);
    assert.ok(both && both !== 'timeout', kind + ': both spreads capture');
    assert.deepEqual(both.ids, ['first', 'second']);
  }
  console.log('Thumbnails of a text that continues onto a spread with a picture captured without waiting for that picture.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
