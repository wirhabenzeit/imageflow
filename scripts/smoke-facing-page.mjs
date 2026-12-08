import assert from 'node:assert/strict';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { copySample } from '../desktop/sample-book.mjs';
import { closeApp, testBook } from './ui-actions.mjs';

// End-to-end check for ctx.facing(): two-pass measured alignment, reactive parameter updates, caption/element rects,
// geometry.mirror, layout picker previews, and facing-cycle detection in the real Electron renderer.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'facing-page-'));
const folder = join(work, 'Facing.imageflow');
let app;
try {
  await copySample(join(root, 'sample/starter'), folder);
  await writeFile(join(folder, 'template/index.tsx'), `import { box, defineTemplate, mm, p, Page, Spread, printFormat } from 'imageflow';
import './styles.css';

export default defineTemplate({
  id: 'facing-smoke', version: '1', contract: 1,
  format: printFormat({
    label: 'Square', trim: { width: mm(200), height: mm(200) },
    bleed: { all: mm(3), binding: mm(0) }, safe: mm(10),
    ends: 'inside-covers', pageCount: { min: 4, max: 8, step: 2 },
  }),
  spreads: ({ spread, page }) => ({
    full: spread({ label: 'Full', render: () => <Spread /> }),
    photoPair: page({
      label: 'Photo pair',
      parameters: {
        edge: p.enum({ label: 'Photo edge', default: 'margin', options: ['margin', 'bleed'] }),
      },
      boxes: {
        hero: box.photo('Upper photo', { caption: p.boolean({ label: 'Show caption', default: false, shows: 'caption' }) }),
        second: box.photo('Lower photo'),
      },
      elements: {
        badge: { label: 'Badge', parameters: { size: p.integer({ label: 'Size', default: 12 }) } },
      },
      render: (ctx) => {
        const bleed = ctx.geometry.page('bleed');
        if (ctx.params.edge === 'bleed') {
          return <Page>
            <ctx.PhotoBox id="hero" rect={{ ...bleed, height: 100 }} />
            <ctx.PhotoBox id="second" rect={{ ...bleed, y: bleed.y + 104, height: bleed.height - 104 }} />
            <ctx.Element id="badge" rect={{ x: 15, y: 15, width: 20, height: 12 }} />
          </Page>;
        }
        const captionRoom = ctx.boxes.hero.params.caption ? 10 : 0;
        const hero = { x: 20, y: 20, width: 160, height: 70 };
        const second = { x: 20, y: 94 + captionRoom, width: 160, height: 60 };
        return <Page>
          <ctx.PhotoBox id="hero" rect={hero} />
          <ctx.Caption box="hero" rect={{ x: 20, y: 92, width: 160, height: 6 }} style={{ margin: 0 }} />
          <ctx.PhotoBox id="second" rect={second} />
          <ctx.Element id="badge" rect={{ x: 20, y: 170, width: 30, height: 12 }} />
        </Page>;
      },
    }),
    storyBleed: page({
      label: 'Story bleed',
      parameters: {
        align: p.enum({ label: 'Photo height', default: 'facing', options: ['facing', 'fixed'] }),
      },
      boxes: {
        hero: box.photo('Photo'),
        body: box.markdown('Story'),
      },
      render: (ctx) => {
        const bleed = ctx.geometry.page('bleed');
        const facing = ctx.params.align === 'facing' ? ctx.facing() : undefined;
        const edges = facing
          ? Object.values(facing.boxes).filter((b) => b.kind === 'photo').map((b) => b.rect.y + b.rect.height)
          : [];
        const bottom = edges.length ? Math.max(...edges) : 130;
        const mirroredBadge = facing?.elements.badge ? ctx.geometry.mirror(facing.elements.badge.rect) : undefined;
        return <Page>
          <div className="probe" data-facing-layout={facing?.layout ?? ''} data-facing-edge={String(facing?.params.edge ?? '')}
            data-facing-caption-y={facing?.boxes.hero?.captionRect ? String(facing.boxes.hero.captionRect.y) : ''}
            data-mirrored-badge-x={mirroredBadge ? String(mirroredBadge.x) : ''}
            data-photo-bottom={String(bottom)} />
          <ctx.PhotoBox id="hero" rect={{ ...bleed, height: bottom - bleed.y }} />
          <ctx.MarkdownBox id="body" rect={{ x: 20, y: bottom + 6, width: 160, height: Math.max(15, 190 - bottom - 6) }} />
        </Page>;
      },
    }),
  }),
});
`);

  const photo = 'aurora';
  await writeFile(join(folder, 'texts/short.md'), 'A short paragraph under the aligned photo.\n');
  const split = (id, pages) => ({ id, definition: 'full', split: true, params: {}, boxes: {}, elements: {}, pages });
  await writeFile(join(folder, 'project.json'), JSON.stringify({
    schemaVersion: 2, title: 'Facing', template: { id: 'facing-smoke', version: '1' },
    texts: { short: 'texts/short.md' },
    spreads: [
      split('aligned', {
        left: { definition: 'photoPair', params: { edge: 'margin' }, boxes: { hero: { photo, params: { caption: false } }, second: { photo, params: {} } }, elements: {} },
        right: { definition: 'storyBleed', params: { align: 'facing' }, boxes: { hero: { photo, params: {} }, body: { text: 'short', params: {} } }, elements: {} },
      }),
      split('cycle', {
        left: { definition: 'storyBleed', params: { align: 'facing' }, boxes: { hero: { photo, params: {} }, body: { params: {} } }, elements: {} },
        right: { definition: 'storyBleed', params: { align: 'facing' }, boxes: { hero: { photo, params: {} }, body: { params: {} } }, elements: {} },
      }),
      split('blank-facing', {
        left: { definition: 'storyBleed', params: { align: 'facing' }, boxes: { hero: { photo, params: {} }, body: { params: {} } }, elements: {} },
      }),
    ],
  }));

  app = await _electron.launch({
    executablePath: electron,
    args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' },
  });
  const w = await testBook(app, folder);
  const ready = 'iframe.book-frame-book[data-current][data-ready]';
  await w.waitForSelector(ready, { state: 'attached' });
  const frame = w.frameLocator(ready);
  const status = await frame.locator('body').evaluate(() => window.imageflowRenderStatus);
  assert.equal(status.state, 'ready', JSON.stringify(status));
  assert.deepEqual(status.errors, []);

  // 1. Aligned spread: right storyBleed aligns to left photoPair's lower photo bottom (94 + 60 = 154 mm),
  // reads facing params and mirrored element x (200 - 20 - 30 = 150 mm).
  const alignedPage = frame.locator('[data-spread="aligned"] [data-if-page="right"] .probe');
  assert.equal(await alignedPage.getAttribute('data-facing-layout'), 'photoPair');
  assert.equal(await alignedPage.getAttribute('data-facing-edge'), 'margin');
  assert.equal(await alignedPage.getAttribute('data-facing-caption-y'), '');
  assert.equal(await alignedPage.getAttribute('data-mirrored-badge-x'), '150');
  const bottomInitial = Number(await alignedPage.getAttribute('data-photo-bottom'));
  assert.ok(Math.abs(bottomInitial - 154) < 0.2, 'expected ~154 mm, got ' + bottomInitial);

  // 2. Cycle spread: both pages called ctx.facing() -> fallback 130 mm and facing-cycle warning on both sides.
  const cycleWarnings = status.warnings.filter((f) => f.spread === 'cycle' && f.code === 'facing-cycle');
  assert.deepEqual(cycleWarnings.map((f) => f.page).sort(), ['left', 'right']);
  assert.equal(await frame.locator('[data-spread="cycle"] [data-if-page="left"] .probe').getAttribute('data-photo-bottom'), '130');
  assert.equal(await frame.locator('[data-spread="cycle"] [data-if-page="right"] .probe').getAttribute('data-photo-bottom'), '130');

  // 3. Blank facing page: returns undefined cleanly with fallback 130 mm and no facing-cycle warning.
  assert.equal(await frame.locator('[data-spread="blank-facing"] [data-if-page="left"] .probe').getAttribute('data-photo-bottom'), '130');
  assert.equal(status.warnings.filter((f) => f.spread === 'blank-facing' && f.code === 'facing-cycle').length, 0);

  // 4. Toggling caption on left photoPair moves lower photo down 10 mm (to 164 mm) and exposes captionRect -> right page follows!
  const rerendered = async (action) => {
    const before = await w.locator(ready).getAttribute('data-revision');
    await action();
    await w.waitForFunction((before) => {
      const f = document.querySelector('iframe.book-frame-book[data-current][data-ready]');
      return f && f.getAttribute('data-revision') !== before;
    }, before);
  };
  const selectSide = async (id, side) => {
    await w.locator('.sheet-label[data-canvas-spread="' + id + '"]').scrollIntoViewIfNeeded();
    const rect = await frame.locator('[data-spread="' + id + '"] .if-sheet').boundingBox();
    assert.ok(rect);
    await w.mouse.click(rect.x + rect.width * (side === 'left' ? .2 : .8), rect.y + 5);
  };
  const inspector = w.getByRole('complementary', { name: 'Inspector', exact: true });
  await selectSide('aligned', 'left');
  await w.getByRole('button', { name: 'Edit Upper photo', exact: true }).click();
  const toolbar = w.locator('.crop-toolbar');
  await toolbar.getByRole('checkbox', { name: 'Show caption', exact: true }).waitFor();
  await rerendered(() => toolbar.getByRole('checkbox', { name: 'Show caption', exact: true }).click());
  await toolbar.getByRole('button', { name: 'Done', exact: true }).click();

  const bottomWithCaption = Number(await alignedPage.getAttribute('data-photo-bottom'));
  assert.ok(Math.abs(bottomWithCaption - 164) < 0.2, 'expected ~164 mm after caption toggle, got ' + bottomWithCaption);
  const captionY = Number(await alignedPage.getAttribute('data-facing-caption-y'));
  assert.ok(Math.abs(captionY - 92) < 0.2, 'expected captionRect.y ~92 mm, got ' + captionY);

  // 5. Layout picker preview for right page of 'aligned' also sees the measured facing page (164 mm).
  await selectSide('aligned', 'right');
  const previewSelector = 'iframe[title="Layout previews"][data-current][data-ready]';
  await inspector.locator(previewSelector).waitFor({ state: 'attached' });
  const previews = inspector.frameLocator(previewSelector);
  const previewStory = previews.locator('[data-spread="storyBleed"] .probe');
  const previewBottom = Number(await previewStory.getAttribute('data-photo-bottom'));
  assert.ok(Math.abs(previewBottom - 164) < 0.2, 'layout preview should align to facing page (~164 mm), got ' + previewBottom);

  // 5b. Switching left page's Photo edge to 'bleed' updates facing.params.edge, mirrored badge, and right page's alignment.
  await selectSide('aligned', 'left');
  await inspector.getByRole('radiogroup', { name: 'Photo edge', exact: true }).waitFor();
  await rerendered(() => inspector.getByRole('radiogroup', { name: 'Photo edge', exact: true }).getByRole('radio', { name: 'bleed', exact: true }).click());
  assert.equal(await alignedPage.getAttribute('data-facing-edge'), 'bleed');
  assert.equal(await alignedPage.getAttribute('data-mirrored-badge-x'), '165');

  // 6. Switching one side of 'cycle' to 'fixed' clears the facing-cycle warning and aligns the other side!
  await selectSide('cycle', 'left');
  await inspector.getByRole('radiogroup', { name: 'Photo height', exact: true }).waitFor();
  await rerendered(() => inspector.getByRole('radiogroup', { name: 'Photo height', exact: true }).getByRole('radio', { name: 'fixed', exact: true }).click());
  const statusAfter = await frame.locator('body').evaluate(() => window.imageflowRenderStatus);
  assert.equal(statusAfter.warnings.filter((f) => f.spread === 'cycle' && f.code === 'facing-cycle').length, 0);
  const resolvedRight = Number(await frame.locator('[data-spread="cycle"] [data-if-page="right"] .probe').getAttribute('data-photo-bottom'));
  assert.ok(Math.abs(resolvedRight - 130) < 0.2, 'expected right page to align to fixed left photo (130 mm), got ' + resolvedRight);
  assert.equal(await frame.locator('[data-spread="cycle"] [data-if-page="right"] .probe').getAttribute('data-facing-layout'), 'storyBleed');

  console.log('smoke-facing-page passed');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
