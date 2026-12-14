import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { copySample } from '../desktop/sample-book.mjs';
import { closeApp, describeBookFrames, layoutArtworkReady, recordCaptures, testBook } from './ui-actions.mjs';

// Texts on the cover (cover-text): a cover layout's Markdown box holds a text of the book on its own. It is flowed and
// composed in the canvas as on a page, reported when it does not fit, never continued inside the book, assigned by
// agents with cover: true, and checked by the cover's own check (the cover PDF's render).
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'cover-text-'));
const folder = join(work, 'Cover text.imageflow');
const projectFile = join(folder, 'project.json');
const ready = '.canvas iframe.canvas-live-frame[data-current][data-ready]';
const replace = (text, from, to) => { assert.ok(text.includes(from), 'The starter template has ' + from); return text.replace(from, to); };
let app, client, window, captures;
let failed = false;

try {
  await copySample(join(root, 'sample/starter'), folder);
  // The starter's back cover text becomes a Markdown box with a composition that reads the document and the header.
  const templateFile = join(folder, 'template/index.tsx');
  let template = await readFile(templateFile, 'utf8');
  template = replace(template, "      boxes: { hero: box.photo('Cover photo') },\n      render: ({ cover, document, geometry: g, PhotoBox, Text }) => {",
    "      boxes: { hero: box.photo('Cover photo'), blurb: { type: 'markdown', label: 'Back text', composition: 'blurb' } },\n" +
    "      render: ({ cover, document, geometry: g, PhotoBox, MarkdownBox, Text }) => {");
  template = replace(template, "{back && <Text presentation=\"inline\" paragraphs parameter=\"backText\" className=\"cover-copy\"\n              rect={{ ...back, x: back.x + 16, y: 36, width: back.width - 32, height: 70 }} />}",
    "<MarkdownBox id=\"blurb\" rect={{ ...back, x: back.x + 16, y: 36, width: back.width - 32, height: 70 }} style={{ fontSize: '14pt', lineHeight: 1.4 }} />\n" +
    "            {back && <Text presentation=\"inline\" paragraphs parameter=\"backText\" className=\"cover-copy\"\n              rect={{ ...back, x: back.x + 16, y: 110, width: back.width - 32, height: 20 }} />}");
  template = replace(template, '\n  compositions: {', `\n  compositions: {
    blurb: ({ blocks, meta }) => <><p className="blurb-title">{String(meta.title ?? '')}</p>{blocks.map((block) => block.node)}</>,`);
  await writeFile(templateFile, template);
  await writeFile(join(folder, 'texts/blurb.md'), '---\ntitle: On the back\n---\n\nA week on *Senja* in March.\n');
  await writeFile(join(folder, 'texts/long.md'), Array.from({ length: 30 }, (_, i) => 'Paragraph ' + (i + 1) +
    ' follows the coast road past the fishing villages, one after another, until the light goes.').join('\n\n') + '\n');
  const project = JSON.parse(await readFile(projectFile, 'utf8'));
  project.texts.blurb = 'texts/blurb.md';
  project.texts.long = 'texts/long.md';
  project.cover = { definition: 'wrapPhoto', params: {}, boxes: { blurb: { text: 'blurb' } }, elements: {} };
  await writeFile(projectFile, JSON.stringify(project, null, 2) + '\n');

  app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
  // The Inspector's default cover previews are pixels from an isolated render window, so read that window for its text.
  captures = recordCaptures(app, async (page) => {
    await page.waitForFunction(() => window.imageflowRenderStatus?.state === 'ready', null, { timeout: 60000 });
    return page.evaluate(() => {
      const box = document.querySelector('[data-spread="wrapPhoto"] [data-box="blurb"]');
      return { title: box?.querySelector('.blurb-title')?.textContent ?? null, text: box?.textContent ?? '' };
    });
  });
  window = await testBook(app, folder);
  window.setDefaultTimeout(30000);
  await window.locator(ready).waitFor();
  await window.locator('.cover-thumb').click();
  await window.locator('.canvas iframe.canvas-live-frame[data-spread=".cover"][data-current][data-ready]').waitFor();
  const frame = window.frameLocator(ready);
  const shown = () => frame.locator('body').evaluate(() => {
    const box = document.querySelector('[data-spread=".cover"] [data-box="blurb"]');
    const { errors, warnings } = window.imageflowRenderStatus;
    return {
      text: box?.textContent ?? null, title: box?.querySelector('.blurb-title')?.textContent ?? null,
      findings: [...errors, ...warnings].filter(({ code }) => /^text-/.test(code)).map(({ code, cover, box }) => ({ code, cover: !!cover, box })),
      flow: window.imageflowRenderStatus.flow['.cover:blurb'],
    };
  });

  // The canvas flows the cover's text through its composition, with the text's header, and reports nothing.
  const first = await shown();
  assert.equal(first.title, 'On the back', 'The composition reads the header on the cover');
  assert.match(first.text, /A week on Senja in March\./);
  assert.deepEqual(first.findings, []);
  assert.deepEqual([first.flow?.part, first.flow?.parts], [1, 1]);

  const connection = await window.evaluate(() => window.imageflow.mcpSettings(true));
  client = new Client({ name: 'Cover text smoke', version: '1' });
  await client.connect(new StdioClientTransport({ ...connection.value.launch, stderr: 'pipe' }));
  async function call(name, args = {}) {
    const result = await client.callTool({ name, arguments: args }, { timeout: 110000 });
    const data = result.structuredContent ?? JSON.parse(result.content.find(item => item.type === 'text').text);
    assert.equal(!!result.isError, false, JSON.stringify(data));
    return data;
  }
  const handle = (await call('list_books')).projects.find((item) => item.folder === folder).project;
  const coverFindings = async () => (await call('check_book', { project: handle, cover: true })).diagnostics
    .filter(({ code }) => /^text-/.test(code)).map(({ code, location }) => ({ code, cover: !!location?.cover, box: location?.box }));
  assert.deepEqual(await coverFindings(), [], 'The cover check flows the text that fits');

  // An agent puts a long text on the cover: it does not fit there. (A text on the cover and a page: tests/cover-text.test.ts.)
  const { revision } = await call('inspect_book', { project: handle, view: 'summary' });
  const result = await call('apply_book_changes', { project: handle, expectedRevision: revision, idempotencyKey: 'long', label: 'Long blurb',
    operations: [{ op: 'assign_source', cover: true, box: 'blurb', kind: 'text', source: 'long' }] });
  assert.equal(result.committed, true, JSON.stringify(result));
  // The book frame is replaced after the change; the new one flows the new text.
  await window.frameLocator(ready).locator('[data-spread=".cover"] [data-box="blurb"]', { hasText: 'Paragraph 1 ' }).waitFor();
  const long = await shown();
  assert.deepEqual(long.findings, [{ code: 'text-overflow', cover: true, box: 'blurb' }], 'Text that does not fit the cover box is an error there');
  assert.ok(!long.text.includes('Paragraph 30'), 'The rest of the text is not drawn');
  assert.deepEqual(await coverFindings(), [{ code: 'text-overflow', cover: true, box: 'blurb' }], 'The cover check reports it too');
  const sources = (await call('inspect_book', { project: handle, view: 'sources', kind: 'text' })).items;
  assert.ok(sources.find(({ id }) => id === 'long').usage.some(({ cover }) => cover), 'The text is used on the cover');
  // Measured as a Markdown box with its text, not as a photo box.
  const inspected = (await call('check_book', { project: handle, cover: true, inspect: { cover: true, box: 'blurb' } })).render.inspection.items;
  assert.deepEqual(inspected.map(({ id, kind, source, print }) => ({ id, kind, source, print })), [{ id: 'blurb', kind: 'markdown', source: 'long', print: undefined }]);

  // Synthetic cover fixtures fill the cover's Markdown box, so their long text overflows it.
  const fixture = async (item) => (await call('check_book', { project: handle,
    fixtures: { cover: { layout: 'wrapPhoto', format: 'blurbJacket', pages: 52 }, cases: [item] } })).fixtures.diagnostics
    // The long-text case fills the string parameters too, which overflow their own nodes (text-overflows-box).
    .filter(({ code }) => /^text-/.test(code) && code !== 'text-overflows-box').map(({ code, location }) => ({ code, cover: !!location?.cover, box: location?.box }));
  assert.deepEqual(await fixture('long-text'), [{ code: 'text-overflow', cover: true, box: 'blurb' }], 'The long-text fixture fills the cover box');

  // The Inspector's default layout previews of the cover are drawn in an isolated capture, which flows its text too.
  await window.locator('.cover-thumb').click();
  await layoutArtworkReady(window, { timeout: 60000 });
  const previews = await captures.waitFor((record) => record.view === 'layouts' && record.spread === '.cover' &&
    !!record.value?.text?.includes('Paragraph 1 '));
  assert.equal(previews.value.title, '', 'The replacement long text has no title in its header');
  assert.match(previews.value.text, /Paragraph 1 /, 'The cover layout capture flows the text');
  console.log('Cover text flow, composition, overflow finding, cover check, agent assignment, inspection, fixtures and layout previews passed.');
} catch (error) {
  failed = true;
  if (window && !window.isClosed()) {
    await window.screenshot({ path: join(work, 'failure.png') }).catch(() => {});
    await writeFile(join(work, 'failure.json'), JSON.stringify({ error: String(error),
      frames: await describeBookFrames(window).catch((failure) => String(failure)) }, null, 2));
  }
  console.error('Cover text smoke failure artifacts:', work);
  throw error;
} finally {
  captures?.stop();
  await client?.close();
  if (app) await closeApp(app);
  if (!failed) await rm(work, { recursive: true, force: true });
}
