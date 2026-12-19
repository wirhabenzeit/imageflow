import { closeApp, showSpread, testBook } from './ui-actions.mjs';
import assert from 'node:assert/strict';
import { cp, mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';

// One Markdown box over several rectangles (`rects`): the text runs through the rectangles in order, and with
// `alignHeads` a head that opens the box leaves the same room at the top of every rectangle. The fixture sets its text
// on a baseline grid with a fractional line (21.4px), where a band that is off by a rounding error falls off the grid.
const root = fileURLToPath(new URL('../', import.meta.url));
await mkdir(join(root, '.build'), { recursive: true });
const work = await mkdtemp(join(root, '.build', 'spread-text-'));
const project = join(work, 'Spread.imageflow');
await mkdir(join(project, 'template'), { recursive: true });
await mkdir(join(project, 'texts'), { recursive: true });
await cp(join(root, 'tests/fixtures/field-notes/template/fonts'), join(project, 'template/fonts'), { recursive: true });
await cp(join(root, 'scripts/fixtures/spread-text/template.tsx'), join(project, 'template/index.tsx'));
await cp(join(root, 'scripts/fixtures/spread-text/styles.css'), join(project, 'template/styles.css'));

const sentences = [
  'We left the yurt before sunrise and followed the stream up into the cold light.',
  'The horses were already grazing above the water, one after another, unbothered by the wind.',
  'Bread, tea and a handful of dried apricots; nobody spoke until the ridge came into view.',
  'On the far side the valley opened and the lake lay flat and silver under a low sky.',
  'A herder waved from his saddle, shouted something we could not understand, and rode on.',
  'By noon the snow had softened and every step sank a little; we counted the passes aloud.',
  'Smoke rose from a stove somewhere below, thin and straight, the only vertical thing in the landscape.',
  'We pitched the tents behind a wall of stones and waited for the evening to settle.',
];
const paragraph = (n) => Array.from({ length: 7 }, (_, i) => sentences[(n * 3 + i) % sentences.length]).join(' ');
const day = (n, title, paragraphs, offset = 0) => '## ' + n + ' June · ' + title + '\n\n' +
  Array.from({ length: paragraphs }, (_, p) => paragraph(n * 5 + p + offset)).join('\n\n');
// A day that opens the box, spills into the second rectangle, and a second day that begins there.
const story = day(12, 'Over the pass', 4) + '\n\n' + day(13, 'Song-Kul', 1).split('. ').slice(0, 4).join('. ') + '.';
const wide = [day(12, 'Over the pass', 9), day(13, 'Song-Kul', 8, 2), day(14, 'The long descent', 7, 4)].join('\n\n');
// The first paragraph grows from variant to variant, which slides the second day's head across the break between the
// rectangles until one of them opens with it.
// Day 12 opens with a title long enough to wrap onto a second line, so its head is taller than day 13's and a head at the
// top of the second rectangle has to grow to the room.
const longTitle = 'Over the pass and down into the long green valley where the horses graze beside the cold river';
const sweep = (sentenceCount) => '## 12 June · ' + longTitle + '\n\n' +
  Array.from({ length: sentenceCount }, (_, i) => sentences[i % sentences.length]).join(' ') + '\n\n' + paragraph(1) + '\n\n' +
  day(13, 'Song-Kul', 1, 3).split('. ').slice(0, 3).join('. ') + '.';
const counts = { grow: [13, 14, 15, 16, 17], stack: [8, 9, 10] };
const texts = { shortHead: sweep(13), aligned: story, plain: story, wide, single: day(12, 'Over the pass', 2), shortfit: day(12, 'Over the pass', 2), short: story, tail: story,
  ...Object.fromEntries(Object.entries(counts).flatMap(([kind, list]) => list.map((n) => [kind + n, sweep(n)]))) };
for (const [id, text] of Object.entries(texts)) await writeFile(join(project, 'texts', id + '.md'), text + '\n');
await writeFile(join(project, 'photos.json'), '{}\n');
const spreads = [['aligned', 'band'], ['plain', 'bandPlain'], ['wide', 'run'], ['single', 'single'], ['shortfit', 'short'], ['short', 'short'], ['tail', 'single'], ['shortHead', 'short'], ['shortHeadTail', 'single'],
  ...Object.entries(counts).flatMap(([kind, list]) => list.map((n) => [kind + n, kind === 'grow' ? 'band' : 'bandStacked']))];
await writeFile(join(project, 'project.json'), JSON.stringify({
  schemaVersion: 1, title: 'Spread text', template: { id: 'spread-text', version: '0.1.0' }, params: {},
  texts: Object.fromEntries(Object.keys(texts).map((id) => [id, 'texts/' + id + '.md'])),
  // `tail` and `shortHeadTail` continue the texts of `short` and `shortHead`, whose second rectangle has no room for text.
  spreads: spreads.map(([id, definition]) => ({ id, definition, params: {}, boxes: { body: { text: id === 'tail' ? 'short' : id === 'shortHeadTail' ? 'shortHead' : id } } })),
}, null, 2));

const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const w = await testBook(app, project);
  w.setDefaultTimeout(60000);
  await w.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { state: 'attached' });
  // The live frame renders only the selected sheet (#511): read each spread after selecting it.
  const read = async (spread) => w.frameLocator(await showSpread(w, spread)).locator('body').evaluate(async (body, spread) => {
    await document.fonts.ready;
    const spans = (element) => getComputedStyle(element).columnSpan === 'all';
    // How far below the top of the box its columns start, in the box's own CSS pixels: the bottom of the heads or the
    // spacer that open it, with their margins. The book may be zoomed, which scales rectangles but not computed lengths.
    const band = (box) => {
      const scale = box.getBoundingClientRect().width / box.offsetWidth;
      const top = box.getBoundingClientRect().top;
      let bottom = 0;
      for (const child of box.children) {
        if (!spans(child) || !/\S/.test(child.textContent) && child.dataset.levelSpacer === undefined) break;
        bottom = (child.getBoundingClientRect().bottom - top) / scale + parseFloat(getComputedStyle(child).marginBottom);
      }
      return bottom;
    };
    const sheet = document.querySelector('[data-spread="' + spread + '"] .if-sheet');
    const rects = [...sheet.querySelectorAll('.if-markdown')].map((box) => {
      const line = parseFloat(getComputedStyle(box).lineHeight);
      return {
        id: box.dataset.box ?? box.dataset.boxRect, rect: Number(box.dataset.rect ?? 0), band: band(box), line,
        spacer: box.querySelector(':scope > [data-level-spacer]') !== null,
        grown: box.querySelector(':scope > [data-band-grown]') !== null,
        opensWithHead: !!box.firstElementChild && spans(box.firstElementChild) && /\S/.test(box.firstElementChild.textContent),
        heads: box.querySelectorAll('.day-head').length, midHeads: [...box.querySelectorAll('.day-head')].filter((head) => head !== box.firstElementChild).length,
        text: box.textContent.trim().length,
      };
    });
    const { errors, warnings } = window.imageflowRenderStatus;
    const finding = ({ code, spread, box }) => ({ code, spread, box });
    return {
      rects,
      extra: sheet.querySelectorAll('[data-box-rect]').length,
      grownHeads: sheet.querySelectorAll('[data-band-grown]').length,
      // A head grown to the room stays in the leading run of a later rectangle; one that was moved on must not carry the
      // growth along, and nothing else gets an inline min-height.
      leaks: [...sheet.querySelectorAll('.if-markdown [style*="min-height"], .if-markdown [data-band-grown]')].filter((head) => {
        const box = head.closest('.if-markdown');
        const lead = [...box.children].slice(0, [...box.children].indexOf(head)).every((sibling) => spans(sibling) && /\S/.test(sibling.textContent));
        return !head.hasAttribute('data-band-grown') || box.dataset.rect === undefined || !lead;
      }).length,
      errors: errors.map(finding), warnings: warnings.map(finding),
    };
  }, spread);
  const shown = { spreads: {}, extra: {}, grownHeads: 0, leaks: 0, errors: [], warnings: [] };
  for (const [id] of spreads) {
    const { rects, extra, grownHeads, leaks, errors, warnings } = await read(id);
    shown.spreads[id] = rects;
    shown.extra[id] = extra;
    shown.grownHeads += grownHeads;
    shown.leaks += leaks;
    // Spreads that continue one text report its findings from either of their frames: count each once.
    for (const [list, found] of [[shown.errors, errors], [shown.warnings, warnings]]) {
      for (const finding of found) if (!list.some((known) => JSON.stringify(known) === JSON.stringify(finding))) list.push(finding);
    }
  }

  const [first, second] = shown.spreads.aligned;
  // alignHeads: the head that opens the first rectangle leaves the same room at the top of the second, down to a rounding error.
  assert.equal(shown.spreads.aligned.length, 2, 'The box is drawn over two rectangles');
  assert.deepEqual(shown.spreads.aligned.map(({ id, rect }) => [id, rect]), [['body', 0], ['body', 1]]);
  assert.ok(first.opensWithHead && first.band > 0, 'The text opens with a head');
  assert.ok(Math.abs(first.band - second.band) < 0.05, 'The second rectangle starts level with the first: ' + first.band + ' vs ' + second.band);
  assert.ok(second.spacer && !second.opensWithHead, 'The second rectangle holds the room as a spacer');
  assert.ok(second.text > 0 && second.midHeads === 1, 'The text continues, and the next day begins in the second rectangle');
  for (const { band, line } of shown.spreads.aligned) {
    const lines = band / line;
    assert.ok(Math.abs(lines - Math.round(lines)) < 0.01, 'The band is a whole number of lines: ' + lines);
  }

  // Without alignHeads each rectangle flows on its own: the second starts at its own top.
  const [plain, plainSecond] = shown.spreads.plain;
  assert.ok(plain.band > 0 && plainSecond.band === 0 && !plainSecond.spacer, 'Without alignHeads the second rectangle keeps its own top');

  // Running text over both pages: heads fall where the text puts them and move nothing else.
  const [run, runSecond] = shown.spreads.wide;
  assert.ok(run.opensWithHead && runSecond.band === 0 && !runSecond.spacer, 'Running text is not aligned');
  assert.ok(run.midHeads + runSecond.midHeads >= 2 && runSecond.text > 0, 'Heads fall in both rectangles');

  // A single rectangle draws no further rectangles.
  assert.equal(shown.extra.single, 0);
  assert.equal(shown.spreads.single.length, 1);
  assert.equal(shown.extra.aligned, 1);

  // A head that opens the second rectangle grows to the room instead of adding to it, whether the head is one element
  // or two whose margins collapse. Some variant of each sweep has to land the head there.
  const landed = { grow: 0, stack: 0 };
  for (const [kind, list] of Object.entries(counts)) for (const n of list) {
    const [one, two] = shown.spreads[kind + n];
    assert.ok(one.opensWithHead, kind + n + ': the text opens with a head');
    if (two.text > 0) assert.ok(Math.abs(one.band - two.band) < 0.05, kind + n + ': ' + one.band + ' vs ' + two.band);
    if (two.opensWithHead) {
      landed[kind]++;
      assert.ok(!two.spacer, kind + n + ': the second rectangle opens with its own head and needs no spacer');
      assert.ok(two.grown, kind + n + ': its head is shorter than the first rectangle\'s, so it grows to the room');
    }
    else if (two.text > 0) assert.ok(two.spacer, kind + n + ': the second rectangle holds the room as a spacer');
  }
  assert.ok(landed.grow > 0 && landed.stack > 0, 'The sweep lands a head at the top of the second rectangle: ' + JSON.stringify(landed));

  // A rectangle the text never reaches gets no spacer, so a short one is no problem: nothing overflows or is reported.
  const [fitFirst, fitSecond] = shown.spreads.shortfit;
  assert.ok(fitFirst.text > 0 && fitSecond.text === 0 && !fitSecond.spacer, 'A rectangle without text holds no spacer');

  // A rectangle shorter than the room has no space for text: it stays empty, the text goes on in the next box, and the
  // book check says why.
  const [shortFirst, shortSecond] = shown.spreads.short;
  assert.ok(shortFirst.text > 0 && shortSecond.text === 0, 'The short rectangle holds no text');
  assert.ok(shown.spreads.tail[0].text > 0, 'The text continues in the next box');
  assert.deepEqual(shown.errors, []);
  // The same when the text that reaches the short rectangle opens with a head: that head grew to the room, did not fit,
  // and went on to the next box without the growth.
  assert.ok(shown.spreads.shortHead[0].opensWithHead && shown.spreads.shortHead[1].text === 0, 'The short rectangle holds no head');
  assert.ok(shown.spreads.shortHeadTail[0].opensWithHead && !shown.spreads.shortHeadTail[0].grown, 'The head that moved on is as the composition made it');
  assert.deepEqual(shown.warnings.map(({ code, spread, box }) => [code, spread, box]),
    [['text-band-too-tall', 'short', 'body'], ['text-band-too-tall', 'shortHead', 'body']]);
  assert.equal(shown.leaks, 0);
  assert.ok(shown.grownHeads > 0, 'Some head was grown to the room');
  console.log('smoke-spread-text ok');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
