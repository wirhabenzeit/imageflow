import { configureSourceStore } from '../desktop/source-store';
import assert from 'node:assert/strict';
import { cp, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { checkProject } from '../desktop/check';
import { emptyBoxes } from '../src/check-report';
import { loadProject } from '../desktop/project';
import { captureProjectRevision, ProjectInputIndex } from '../desktop/revisions';
import type { RenderStatus } from '../src/desktop';
import { mm } from '../src/format';
import { PreviewError } from '../src/preview';
import { authoringErrorResult } from '../desktop/authoring-errors';
import { CheckRenditionCache } from '../desktop/check-cache';
import { photoFile } from '../desktop/photos';
import { diagnosticSchema } from '../src/mcp-results';

// These tests exercise the consistency boundary; rendering itself is checked by the desktop smoke tests.
const status: Extract<RenderStatus, { state: 'ready' }> = {
  state: 'ready', pages: 2, units: [], errors: [], warnings: [], flow: {}, anchors: [],
  template: {
    version: '1', parameters: {}, spreads: {}, formatId: 'default', formats: {},
    format: {
      label: 'Check test', trim: { width: mm(100), height: mm(100) },
      bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) },
      safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
      structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
      output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
    },
  },
};

async function fixture(t: TestContext) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-check-')));
  t.after(() => rm(work, { recursive: true, force: true }));
  const folder = join(work, 'book');
  const cache = join(work, 'cache');
  configureSourceStore(join(work, 'source-cache'));
  await mkdir(cache);
  await cp(resolve('tests/fixtures/field-notes'), folder, { recursive: true, filter: (path) => !path.includes('.imageflow') });
  return { book: await loadProject(folder, cache, true), cache, folder };
}

test('a reverted edit invalidates a running check and its private cache cannot contaminate the next check', async (t) => {
  const { book, cache, folder } = await fixture(t);
  const text = join(folder, 'texts/arrival.md');
  const original = await readFile(text);
  const revision = await captureProjectRevision(folder);
  let rejectedCache = '';
  const rejected = await checkProject(book, cache, {}, async (snapshot) => {
    rejectedCache = snapshot.cache;
    assert.equal(snapshot.readOnly, true);
    await writeFile(join(snapshot.cache, 'poisoned-rendition'), 'changed pixels');
    await writeFile(text, 'Changed during rendering');
    await writeFile(text, original);
    return { status };
  }, new AbortController().signal);
  assert.equal(await captureProjectRevision(folder), revision);
  assert.equal(rejected.state, 'error');
  assert.equal(rejected.diagnostics[0].code, 'source-changed');
  assert.equal(rejected.render, undefined);
  assert.equal(rejected.image, undefined);
  assert.deepEqual(await readdir(cache), []);
  const accepted = await checkProject(book, cache, { expectedRevision: revision }, async (snapshot) => {
    assert.notEqual(snapshot.cache, rejectedCache);
    // Photos are read in place, not copied for the check (F-037).
    assert.deepEqual(await readdir(snapshot.cache), []);
    assert.ok(snapshot.photos.size > 0 && [...snapshot.photos.values()].every((photo) => photo.original.startsWith(join(folder, 'photos'))));
    return { status };
  }, new AbortController().signal);
  assert.equal(accepted.state, 'ready', JSON.stringify(accepted.diagnostics));
  assert.equal(accepted.revision, revision);
  assert.deepEqual(await readdir(cache), []);
  await assert.rejects(readdir(join(folder, '.imageflow')), { code: 'ENOENT' });
});

test('a shared input index rejects in-render invalidation without rehashing unchanged photos', async (t) => {
  const { book, cache, folder } = await fixture(t);
  const index = new ProjectInputIndex(folder);
  t.after(() => index.close());
  const rejected = await checkProject(book, cache, {}, async () => {
    index.invalidate('template/index.tsx');
    return { status };
  }, new AbortController().signal, index);
  assert.equal(rejected.state, 'error');
  assert.equal(rejected.diagnostics[0].code, 'source-changed');
  const hashedPhotos = index.metrics.photoBytesHashed;
  assert.ok(hashedPhotos > 0);
  const ready = await checkProject(book, cache, {}, async () => ({ status }), new AbortController().signal, index);
  assert.equal(ready.state, 'ready');
  assert.equal(index.metrics.photoBytesHashed, hashedPhotos);
});

test('stale requests do not load or render a new book', async (t) => {
  const { book, cache } = await fixture(t);
  let rendered = false;
  const result = await checkProject(book, cache, { expectedRevision: '0'.repeat(64) }, async () => {
    rendered = true;
    return { status };
  }, new AbortController().signal);
  assert.equal(result.state, 'error');
  assert.equal(result.diagnostics[0].code, 'revision-conflict');
  assert.equal(result.checks.bundle, 'not-run');
  assert.equal(rendered, false);
  assert.deepEqual(await readdir(cache), []);
});

test('compile failures retain source locations and malformed project data is not misreported as a bundle failure', async (t) => {
  const { book, cache, folder } = await fixture(t);
  const render = async () => { assert.fail('Invalid input must not reach the renderer.'); };
  await writeFile(join(folder, 'template/index.tsx'), 'export default );');
  const compiled = await checkProject(book, cache, {}, render, new AbortController().signal);
  assert.equal(compiled.checks.bundle, 'failed');
  assert.equal(compiled.checks.layout, 'not-run');
  assert.equal(compiled.diagnostics[0].code, 'template-compile-error');
  assert.equal(compiled.diagnostics[0].location?.path, 'template/index.tsx');
  assert.equal(compiled.diagnostics[0].location?.line, 1);
  await writeFile(join(folder, 'project.json'), '{');
  const malformed = await checkProject(book, cache, {}, render, new AbortController().signal);
  assert.equal(malformed.checks.bundle, 'not-run');
  assert.equal(malformed.diagnostics[0].stage, 'project');
  assert.match(malformed.diagnostics[0].message, /invalid JSON/);
  assert.deepEqual(await readdir(cache), []);
});

test('cancelling during rendering cleans up the check cache', async (t) => {
  const { book, cache } = await fixture(t);
  const controller = new AbortController();
  await assert.rejects(checkProject(book, cache, {}, async (snapshot) => {
    await writeFile(join(snapshot.cache, 'rendition'), 'pixels');
    controller.abort();
    return { status };
  }, controller.signal), { name: 'AbortError' });
  assert.deepEqual(await readdir(cache), []);
});

test('a render failure keeps its error identity when cancellation arrives concurrently', async (t) => {
  const { book, cache } = await fixture(t);
  const controller = new AbortController();
  const failure = new PreviewError('preview-capture-failed', 'Unable to capture the requested page.');
  await assert.rejects(checkProject(book, cache, {}, async () => {
    controller.abort(new Error('Request deadline elapsed.'));
    throw failure;
  }, controller.signal), (error) => {
    assert.equal(error, failure);
    assert.equal(authoringErrorResult(error, controller.signal).error.code, 'PREVIEW_CAPTURE_FAILED');
    return true;
  });
  assert.deepEqual(await readdir(cache), []);
});

test('verified renditions survive template changes but rejected private output never replaces them', async (t) => {
  const { book, cache, folder } = await fixture(t);
  const index = new ProjectInputIndex(folder);
  const renditions = new CheckRenditionCache();
  t.after(async () => { index.close(); await renditions.close(); });
  const signal = new AbortController().signal;
  let file = '';
  let trusted: Buffer;
  const first = await checkProject(book, cache, {}, async (snapshot) => {
    const path = await photoFile([...snapshot.photos.values()][0], 'thumb');
    file = basename(path);
    trusted = await readFile(path);
    return { status };
  }, signal, index, renditions);
  assert.equal(first.state, 'ready');
  const text = join(folder, 'texts/arrival.md');
  const original = await readFile(text);
  const rejected = await checkProject(book, cache, {}, async (snapshot) => {
    assert.deepEqual(await readFile(join(snapshot.cache, file)), trusted);
    // Renditions publish via rename; an unsuccessful check must not alter the retained generation.
    await writeFile(join(snapshot.cache, 'replacement'), 'unverified output');
    await rename(join(snapshot.cache, 'replacement'), join(snapshot.cache, file));
    await writeFile(text, '# Changed during rendering');
    return { status };
  }, signal, index, renditions);
  assert.equal(rejected.diagnostics[0].code, 'source-changed');
  await writeFile(text, original);
  const css = join(folder, 'template/styles.css');
  await writeFile(css, await readFile(css, 'utf8') + '\n/* Template authoring */');
  const accepted = await checkProject(book, cache, {}, async (snapshot) => {
    assert.deepEqual(await readFile(join(snapshot.cache, file)), trusted);
    return { status };
  }, signal, index, renditions);
  assert.equal(accepted.state, 'ready');
  await renditions.close();
  assert.deepEqual(await readdir(cache), []);
});

test('render findings keep their codes, locations, measured values and suggested fixes', async (t) => {
  const { book, cache } = await fixture(t);
  const findings: Extract<RenderStatus, { state: 'ready' }> = {
    ...status,
    errors: [
      { message: 'Photo is 120 ppi (minimum 240).', spread: 's1', where: 'Pages 2–3 · Story', code: 'photo-resolution-low', box: 'hero',
        source: 'ph-1', details: { ppi: 120, minimumPpi: 240 }, suggestion: 'Zoom the crop out.' },
      { message: 'Untyped finding.' },
    ],
    warnings: [{ message: 'Text is smaller than the format minimum.', spread: 's2', code: 'text-too-small', element: 'caption', details: {} }],
  };
  const result = await checkProject(book, cache, {}, async () => ({ status: findings }), new AbortController().signal);
  assert.equal(result.state, 'ready');
  assert.deepEqual(result.diagnostics, [
    { code: 'photo-resolution-low', stage: 'render', severity: 'error', message: 'Photo is 120 ppi (minimum 240).',
      location: { spread: 's1', box: 'hero', source: 'ph-1', where: 'Pages 2–3 · Story' },
      details: { ppi: 120, minimumPpi: 240 }, suggestion: 'Zoom the crop out.' },
    { code: 'layout-error', stage: 'render', severity: 'error', message: 'Untyped finding.' },
    { code: 'text-too-small', stage: 'render', severity: 'warning', message: 'Text is smaller than the format minimum.',
      location: { spread: 's2', element: 'caption' } },
  ]);
});

test('typechecking reports failures alongside usable artwork and discards diagnostics if inputs change', async (t) => {
  const { book, cache, folder } = await fixture(t);
  const types = { files: ['template/index.tsx'], totalDiagnostics: 1, truncated: false, elapsedMs: 10,
    diagnostics: [{ code: 'typescript-error', stage: 'template' as const, severity: 'error' as const, message: 'Wrong type.',
      location: { path: 'template/index.tsx', line: 1, column: 1 } }] };
  let rendered = false;
  const ready = await checkProject(book, cache, { typescript: true }, async () => { rendered = true; return { status }; },
    new AbortController().signal, undefined, undefined, undefined, async () => types);
  assert.equal(rendered, true);
  assert.equal(ready.state, 'ready');
  assert.equal(ready.checks.typescript, 'failed');
  assert.equal(ready.diagnostics[0].code, 'typescript-error');
  assert.equal(ready.typecheck?.totalDiagnostics, 1);
  const changed = await checkProject(book, cache, { typescript: true }, async () => assert.fail('Changed inputs must not render.'),
    new AbortController().signal, undefined, undefined, undefined, async () => {
      await writeFile(join(folder, 'template/new.ts'), 'export const newValue = 1;');
      return types;
    });
  assert.equal(changed.state, 'error');
  assert.equal(changed.diagnostics[0].code, 'source-changed');
  assert.equal(changed.typecheck, undefined);
  assert.equal(changed.checks.typescript, 'not-run');
});

test('a check sums up originals that are elsewhere, and keeps every other finding and the render’s own list', async (t) => {
  const { book, cache } = await fixture(t);
  const away = (spread: string, box: string, source: string) => ({ message: 'Original on another Mac. Showing a cached preview; the original is required for print.', code: 'source-unavailable',
    spread, where: 'Pages 2–3', box, source, sourceKind: 'photo' as const, problem: 'Original on another Mac', away: 'other-mac' as const });
  const errors = [away('one', 'hero', 'a'), { message: 'Original missing: /b.jpg. Showing a cached preview; the original is required for print.', code: 'source-unavailable', spread: 'one', box: 'side', source: 'b', sourceKind: 'photo' as const, problem: 'Original missing: /b.jpg' },
    away('two', 'hero', 'c')];
  const result = await checkProject(book, cache, {}, async () => ({ status: { ...status, errors, warnings: [{ message: 'Photo d.jpg · Original on another Mac', code: 'project-input', source: 'd', sourceKind: 'photo', away: 'other-mac' }] } }),
    new AbortController().signal);
  assert.equal(result.state, 'ready', JSON.stringify(result.diagnostics));
  assert.deepEqual(result.diagnostics.map(({ code, severity, location, occurrences }) => [code, severity, location?.source, occurrences?.map(({ spread, source }) => spread + ':' + source)]),
    [['source-unavailable', 'error', 'b', undefined], ['source-unavailable', 'warning', undefined, ['one:a', 'two:c']]]);
  assert.ok(result.diagnostics.every((diagnostic) => diagnosticSchema.safeParse(diagnostic).success));
  assert.equal(result.render!.errors.length, 3, 'the editor and the pages marked as proofs go by the render itself');
});

test('a preview target may be the start of a spread ID, and one that names no spread costs no render (API-023)', async (t) => {
  const { book, cache } = await fixture(t);
  const [first] = book.project.spreads;
  const drafted = { ...book, project: { ...book.project, spreads: [{ ...first, id: '75c40095-aaaa-bbbb' }, { ...first, id: '75c4009f-other' }] } };
  let rendered: unknown[] = [];
  const check = (request: Record<string, unknown>) => checkProject(book, cache, request, async (_snapshot, preview, _signal, inspect) => {
    rendered.push(preview?.target, inspect?.spread);
    return { status };
  }, new AbortController().signal, undefined, undefined, () => ({ book: drafted, preview: request.preview as never, inspect: request.inspect as never }));
  assert.equal((await check({ preview: { target: { spread: '75c40095' } } })).state, 'ready');
  assert.deepEqual(rendered[0], { spread: '75c40095-aaaa-bbbb' });
  rendered = [];
  await check({ preview: { target: { spreads: ['75c40095', '75c4009f-other'] } }, inspect: { spread: '75c40095' } });
  assert.deepEqual([(rendered[0] as { spreads: string[] }).spreads, rendered[1]], [['75c40095-aaaa-bbbb', '75c4009f-other'], '75c40095-aaaa-bbbb']);
  rendered = [];
  for (const [spread, message] of [['75c400', /Several spreads start with 75c400: 75c40095-aaaa-bbbb, 75c4009f-other/], ['75c40', /does not exist/], ['nothing-like-it', /does not exist/]] as const) {
    const result = await check({ preview: { target: { spread } } });
    assert.equal(result.state, 'error');
    assert.equal(result.diagnostics[0].code, 'spread-not-found');
    assert.match(result.diagnostics[0].message, message);
  }
  assert.deepEqual(rendered, [], 'nothing was rendered');
});

test('several empty photo boxes are one finding with their places', () => {
  const empty = (spread: string, box: string) => ({ code: 'photo-box-empty', stage: 'render' as const, severity: 'warning' as const,
    message: 'Photo box ' + box + ' is empty, so it prints nothing.', location: { spread, page: 'right' as const, box, where: 'Pages 16–17' } });
  const other = { code: 'text-overflow', stage: 'render' as const, severity: 'warning' as const, message: 'Does not fit.' };
  const one = [empty('details', 'third')];
  assert.equal(emptyBoxes(one), one);
  const merged = emptyBoxes([other, empty('details', 'third'), empty('details', 'fourth')]);
  assert.deepEqual(merged.map(({ code }) => code), ['text-overflow', 'photo-box-empty']);
  assert.equal(merged[1].message, '2 photo boxes are empty, so they print nothing.');
  assert.deepEqual(merged[1].occurrences, [{ spread: 'details', page: 'right', box: 'third', where: 'Pages 16–17' },
    { spread: 'details', page: 'right', box: 'fourth', where: 'Pages 16–17' }]);
});
