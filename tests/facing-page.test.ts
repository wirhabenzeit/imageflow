import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createElement } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { mm, pageSequence, printFormat, resolveFormat } from '../src/format';
import { boundGeometry, geometry } from '../src/geometry';
import { measureFacingPage, planFacingPass } from '../src/facing-page';
import { layoutFootprint } from '../src/layouts';
import { p } from '../src/parameters';
import { projectSchema } from '../src/project';
import type { RenderProject, SpreadState } from '../src/project';
import { capabilities, contract1Capabilities } from '../src/runtime-exports';
import { pauseRenderedImages, renderedImagesPaused } from '../src/rendered-image';
import { bookIndex, box, chooseFormat, normalizeTemplate, Page, Spread, SpreadView, templateSchema } from '../src/template';
import type { FacingPage, RenderContext } from '../src/template';
import { textAssignments } from '../src/text-assignments';

const format = printFormat({
  label: 'Book', trim: { width: mm(200), height: mm(240) },
  bleed: { all: mm(3), binding: mm(0) }, safe: { all: mm(10), binding: mm(18) },
  pageCount: { min: 2, max: 100, step: 2 }, ends: 'inside-covers',
});

test('facing-page joins contract-1 baseline capabilities', () => {
  assert.ok((contract1Capabilities as readonly string[]).includes('facing-page'));
  assert.ok((capabilities as readonly string[]).includes('facing-page'));
});

test('geometry.mirror flips a page-local rectangle horizontally across trim width', () => {
  const resolved = resolveFormat(format);
  assert.deepEqual(geometry.mirror(resolved, { x: 25, y: 40, width: 80, height: 60 }), { x: 95, y: 40, width: 80, height: 60 });
  const bound = boundGeometry(resolved, { side: 'right' });
  assert.deepEqual(bound.mirror({ x: 10, y: 20, width: 50, height: 30 }), { x: 140, y: 20, width: 50, height: 30 });
});

test('planFacingPass schedules only one-sided split requests and flags mutual cycles', () => {
  const pageState = (definition: string) => ({ definition, params: {}, boxes: {}, elements: {} });
  const splitPair: SpreadState = {
    id: 's1', definition: 'full', split: true, params: {}, boxes: {}, elements: {},
    pages: { left: pageState('photo'), right: pageState('story') },
  };
  const splitBlank: SpreadState = {
    id: 's2', definition: 'full', split: true, params: {}, boxes: {}, elements: {},
    pages: { left: pageState('story') },
  };
  const splitCycle: SpreadState = {
    id: 's3', definition: 'full', split: true, params: {}, boxes: {}, elements: {},
    pages: { left: pageState('story'), right: pageState('story') },
  };
  const singleEnd: SpreadState = {
    id: 's4', definition: 'story', params: {}, boxes: {}, elements: {},
  };

  const plan = planFacingPass(
    [splitPair, splitBlank, splitCycle, singleEnd],
    new Set(['s1:right', 's2:left', 's3:left', 's3:right', 's4:right']),
  );
  assert.deepEqual(plan.toResolve.map(({ spread, requester, facing }) => [spread.id, requester, facing]), [['s1', 'right', 'left']]);
  assert.deepEqual(plan.cycles, [{ spread: 's3', page: 'left' }, { spread: 's3', page: 'right' }]);
});

test('SpreadView records ctx.facing() requests in pass 1 and supplies resolved FacingPage in pass 2', () => {
  const template = chooseFormat(templateSchema.parse(normalizeTemplate({
    id: 'facing-unit', version: '1', contract: 1, format,
    spreads: ({ spread, page }: { spread: <T>(x: T) => T; page: <T>(x: T) => T }) => ({
      full: spread({
        label: 'Full',
        render: (ctx: RenderContext) => createElement(Spread, null, String(ctx.facing() === undefined)),
      }),
      photo: page({
        label: 'Photo',
        render: () => createElement(Page, null, 'photo'),
      }),
      story: page({
        label: 'Story',
        parameters: { align: p.boolean({ label: 'Align', default: true }) },
        render: (ctx: RenderContext) => {
          const facing = ctx.params.align ? ctx.facing() : undefined;
          return createElement(Page, null, createElement('div', { 'data-aligned': facing ? String(facing.boxes.hero?.rect.height) : 'none' }));
        },
      }),
    }),
  })));

  const split: SpreadState = {
    id: 's1', definition: 'full', split: true, params: {}, boxes: {}, elements: {},
    pages: {
      left: { definition: 'photo', params: {}, boxes: {}, elements: {} },
      right: { definition: 'story', params: { align: true }, boxes: {}, elements: {} },
    },
  };
  const input: RenderProject = {
    project: projectSchema.parse({ schemaVersion: 2, title: 'Facing', template: { id: 'facing-unit', version: '1' }, spreads: [split] }),
    mode: 'edit', template: { script: '', assets: {} }, photos: {}, texts: {}, files: {},
  };
  const sequence = pageSequence(input.project.spreads.map((s) => layoutFootprint(s, template.spreads)), format);
  const index = bookIndex(input, template, sequence);
  const positions = textAssignments(input, template).positions;

  // Pass 1: records only the side that actually called ctx.facing().
  const requested = new Set<string>();
  const pass1 = renderToStaticMarkup(createElement(SpreadView, {
    book: input, template, format: resolveFormat(format), spread: input.project.spreads[0],
    page: sequence.spreads[0].page, index, positions, renderPhotos: false, facing: { requested },
  }));
  assert.deepEqual([...requested], ['s1:right']);
  assert.match(pass1, /data-aligned="none"/);

  // Pass 2: supplies the measured FacingPage to the requesting side.
  const facingPage: FacingPage = {
    layout: 'photo', side: 'left', params: {},
    boxes: { hero: { kind: 'photo', rect: { x: 20, y: 30, width: 160, height: 112.5 }, photo: null, params: {} } },
    elements: {},
  };
  const pass2 = renderToStaticMarkup(createElement(SpreadView, {
    book: input, template, format: resolveFormat(format), spread: input.project.spreads[0],
    page: sequence.spreads[0].page, index, positions, renderPhotos: false,
    facing: { resolved: new Map([['s1:right', facingPage]]) },
  }));
  assert.match(pass2, /data-aligned="112\.5"/);

  // When align is false, ctx.facing() is not called and nothing is recorded.
  const noAlign = structuredClone(input);
  noAlign.project.spreads[0].pages!.right!.params.align = false;
  const requestedOff = new Set<string>();
  renderToStaticMarkup(createElement(SpreadView, {
    book: noAlign, template, format: resolveFormat(format), spread: noAlign.project.spreads[0],
    page: sequence.spreads[0].page, index, positions, renderPhotos: false, facing: { requested: requestedOff },
  }));
  assert.deepEqual([...requestedOff], []);
});

test('measureFacingPage converts DOM rectangles to page-local mm with resolved params, captions, sets and elements', () => {
  const template = chooseFormat(templateSchema.parse(normalizeTemplate({
    id: 'measure-unit', version: '1', contract: 1, format,
    spreads: ({ page }: { page: <T>(x: T) => T }) => ({
      gallery: page({
        label: 'Gallery',
        parameters: { edge: p.enum({ label: 'Edge', default: 'margin', options: ['margin', 'bleed'] }) },
        boxes: {
          hero: box.photo('Hero', { caption: p.boolean({ label: 'Caption', default: false, shows: 'caption' }) }),
          body: box.markdown('Story'),
          strip: box.photoSet('Strip', { max: 4, parameters: { frame: p.boolean({ label: 'Frame', default: true }) } }),
        },
        elements: { map: { label: 'Map', parameters: { zoom: p.integer({ label: 'Zoom', default: 10 }) } } },
        render: () => createElement(Page),
      }),
    }),
  })));
  const spread: SpreadState = {
    id: 's1', definition: 'gallery', split: true, params: {}, boxes: {}, elements: {},
    pages: {
      left: {
        definition: 'gallery',
        params: { edge: 'bleed' },
        boxes: {
          hero: { photo: 'p1', params: { caption: true } },
          body: { text: 'story', params: {} },
          'strip-1': { photo: 'p1', params: {} },
        },
        sets: { strip: ['strip-1'] },
        elements: { map: { params: { zoom: 12 } } },
      },
    },
  };
  const input: RenderProject = {
    project: projectSchema.parse({ schemaVersion: 2, title: 'Measure', template: { id: 'measure-unit', version: '1' },
      texts: { story: 'texts/story.md' }, spreads: [spread] }),
    mode: 'edit', template: { script: '', assets: {} },
    photos: { p1: { src: 'x', width: 3000, height: 2000, caption: 'Summit' } },
    texts: { story: 'Hello' }, files: {},
  };

  // Fake 2 px/mm layout (page trim 200 × 240 mm -> 400 × 480 px at offset (100, 50)).
  const node = (dataset: Record<string, string>, xMm: number, yMm: number, wMm: number, hMm: number) => ({
    dataset,
    getBoundingClientRect: () => ({ left: 100 + xMm * 2, top: 50 + yMm * 2, width: wMm * 2, height: hMm * 2 }),
  });
  const boxNodes = [
    node({ box: 'hero', boxType: 'photo' }, 20, 30, 160, 100),
    node({ box: 'body', boxType: 'markdown' }, 20, 145, 75, 70),
    node({ box: 'strip-1', boxType: 'photo', set: 'strip' }, 105, 145, 75, 50),
  ];
  const extraRectNodes = [node({ boxRect: 'body', rect: '1' }, 105, 145, 75, 70)];
  const captionNodes = [node({ caption: 'hero' }, 20, 132.5, 160, 5)];
  const elementNodes = [node({ element: 'map' }, 20, 200, 160, 25)];
  const pageEl = {
    getBoundingClientRect: () => ({ left: 100, top: 50, width: 400, height: 480 }),
    querySelectorAll: (selector: string) =>
      selector === '[data-box]' ? boxNodes
        : selector === '[data-box-rect]' ? extraRectNodes
          : selector === '[data-caption]' ? captionNodes
            : selector === '[data-element]' ? elementNodes : [],
  } as unknown as HTMLElement;

  const measured = measureFacingPage(pageEl, spread, 'left', input, template, resolveFormat(format), {});
  assert.ok(measured);
  assert.equal(measured.layout, 'gallery');
  assert.equal(measured.side, 'left');
  assert.deepEqual(measured.params, { edge: 'bleed' });
  assert.deepEqual(measured.boxes.hero, {
    kind: 'photo',
    rect: { x: 20, y: 30, width: 160, height: 100 },
    captionRect: { x: 20, y: 132.5, width: 160, height: 5 },
    photo: { width: 3000, height: 2000, caption: 'Summit' },
    params: { caption: true },
  });
  assert.deepEqual(measured.boxes.body, {
    kind: 'markdown',
    rect: { x: 20, y: 145, width: 75, height: 70 },
    rects: [{ x: 20, y: 145, width: 75, height: 70 }, { x: 105, y: 145, width: 75, height: 70 }],
    params: {},
  });
  assert.deepEqual(measured.boxes['strip-1'], {
    kind: 'photo',
    rect: { x: 105, y: 145, width: 75, height: 50 },
    photo: { width: 3000, height: 2000, caption: 'Summit' },
    params: { frame: true },
  });
  assert.deepEqual(measured.elements.map, {
    rect: { x: 20, y: 200, width: 160, height: 25 },
    params: { zoom: 12 },
  });
  assert.ok(Object.isFrozen(measured));
  assert.ok(Object.isFrozen(measured.boxes.hero.rect));
});

test('ctx.facing() returns undefined and records no request in a format without facing pages, even on a leftover split spread', () => {
  const singleFormat = printFormat({
    label: 'Cards', trim: { width: mm(150), height: mm(200) }, facingPages: false,
    bleed: mm(3), safe: mm(10), pageCount: { min: 1, max: 20, step: 1 },
  });
  const template = chooseFormat(templateSchema.parse(normalizeTemplate({
    id: 'non-facing-unit', version: '1', contract: 1, format: singleFormat,
    spreads: ({ page }: { page: <T>(x: T) => T }) => ({
      story: page({
        label: 'Story',
        render: (ctx: RenderContext) => createElement(Page, null,
          createElement('div', { 'data-facing': ctx.facing() ? 'present' : 'none' })),
      }),
    }),
  })));
  const leftoverSplit: SpreadState = {
    id: 's1', definition: 'story', split: true, params: {}, boxes: {}, elements: {},
    pages: {
      left: { definition: 'story', params: {}, boxes: {}, elements: {} },
      right: { definition: 'story', params: {}, boxes: {}, elements: {} },
    },
  };
  const input: RenderProject = {
    project: projectSchema.parse({ schemaVersion: 2, title: 'Cards', template: { id: 'non-facing-unit', version: '1' }, spreads: [leftoverSplit] }),
    mode: 'edit', template: { script: '', assets: {} }, photos: {}, texts: {}, files: {},
  };
  const resolved = resolveFormat(singleFormat);
  const requested = new Set<string>();
  const fakeFacing: FacingPage = { layout: 'story', side: 'left', params: {}, boxes: {}, elements: {} };
  const html = renderToStaticMarkup(createElement(SpreadView, {
    book: input, template, format: resolved, spread: input.project.spreads[0],
    page: { number: 1 }, index: { pages: 1, anchors: [] }, positions: {}, renderPhotos: false,
    facing: { requested, resolved: new Map([['s1:right', fakeFacing], ['s1:left', fakeFacing]]) },
  }));
  assert.deepEqual([...requested], []);
  assert.doesNotMatch(html, /data-facing="present"/);
  assert.equal((html.match(/data-facing="none"/g) ?? []).length, 2);
});

test('pauseRenderedImages counts overlapping holds instead of toggling a single boolean', () => {
  assert.equal(renderedImagesPaused(), false);
  pauseRenderedImages(true);
  pauseRenderedImages(true);
  assert.equal(renderedImagesPaused(), true);
  pauseRenderedImages(false);
  assert.equal(renderedImagesPaused(), true, 'second hold keeps pictures paused');
  pauseRenderedImages(false);
  assert.equal(renderedImagesPaused(), false);
  // Extra releases never go negative.
  pauseRenderedImages(false);
  assert.equal(renderedImagesPaused(), false);
});
