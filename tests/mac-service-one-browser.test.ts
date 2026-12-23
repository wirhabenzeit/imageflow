import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { registerHooks } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { build } from 'esbuild';
import { PDFDocument } from 'pdf-lib';
import { mm, pdfPoints, printFormat, resolveFormat } from '../src/format';
import { protocolVersion } from '../src/service-protocol';
import { nightly } from './nightly';

// A document service whose app hosts the pages for template code never loads Playwright, the other host
// (mac/service/pages.ts): here loading it fails. No browser is started.

const refused = 'Playwright is not to be loaded';
let asked = 0;
registerHooks({
  resolve(specifier, context, next) {
    if (/^playwright/.test(specifier)) { asked++; throw new Error(refused); }
    return next(specifier, context);
  },
});

const format = printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5),
  ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } });
const info = { id: 'isolation', version: '1', parameters: {}, formatId: 'default', formats: { default: 'Square' }, format,
  spreads: { one: { label: 'One', span: 'spread', parameters: {}, boxes: {}, elements: {} } } };
const status = JSON.stringify({ status: { state: 'ready', pages: 2, errors: [], warnings: [], flow: {}, anchors: [],
  template: info, units: [{ side: 'spread', spread: 'coast', where: 'Spread 1' }] } });

// The service bundled here and only now loaded, so that an import of Playwright anywhere in it, also a plain one at the
// top of a module, meets the hook above. Beside the test bundles, two folders below the repository, as the service is.
async function service() {
  const outfile = resolve('.build/unit/one-browser-service.mjs');
  await build({ entryPoints: [resolve('mac/service/session.ts')], outfile, bundle: true, platform: 'node', format: 'esm',
    packages: 'external', logLevel: 'silent' });
  return await import(pathToFileURL(outfile).href) as typeof import('../mac/service/session');
}

/** A service with an app that answers what it asks: a render's page with a ready status, a print with a PDF. */
async function wire(t: TestContext, hiddenPages: boolean) {
  const { createSession, createNodeBackend } = await service();
  const work = await mkdtemp(join(tmpdir(), 'imageflow-one-browser-'));
  let session: ReturnType<typeof createSession> | undefined;
  t.after(async () => {
    await session?.close();
    await rm(work, { recursive: true, force: true });
  });
  const sent: any[] = [];
  let lastID = 0;
  const until = async (find: () => any) => {
    for (const end = Date.now() + 60_000; Date.now() < end; await new Promise((done) => setTimeout(done, 5))) {
      const found = find();
      if (found) return found;
    }
    throw new Error('Timed out.');
  };
  let book: string | undefined;
  const request = (op: string, params: object = {}) => {
    const id = ++lastID;
    session!.receive(JSON.stringify({ kind: 'request', id, op, book: op === 'openBook' ? undefined : book, params }));
    return until(() => sent.find((message) => message.kind === 'response' && message.id === id));
  };
  const asked: string[] = [];
  const answer = async ({ id, op, params }: any) => {
    asked.push(op);
    let result: object = {};
    if (op === 'printHiddenPage') {
      const pdf = await PDFDocument.create();
      const resolved = resolveFormat(format);
      pdf.addPage([pdfPoints(resolved.outputWidth), pdfPoints(resolved.height)]);
      await writeFile(params.path, await pdf.save());
      result = { value: '' };
    } else if (op !== 'closeHiddenPage') {
      const declarations = params.url?.includes('view=declarations');
      result = { value: declarations ? JSON.stringify({ info, defaultFormatId: 'default' }) : params.script?.includes('imageflowSheetTitles(') ? '{}' : status };
    }
    session!.receive(JSON.stringify({ kind: 'response', id, result }));
  };
  await mkdir(join(work, 'user-data'));
  session = createSession((line) => {
    const message = JSON.parse(line);
    sent.push(message);
    if (message.kind === 'request') void answer(message);
  }, {
    openBackend: async (app) => await createNodeBackend({ userData: join(work, 'user-data'), book: '', edit: '', app }),
    startEditor: async (backend) => {
      (backend as Awaited<ReturnType<typeof createNodeBackend>>).setOrigins({ editorOrigin: 'http://editor', renderOrigin: 'http://render' });
      return { url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' },
        ready: async () => {}, select: async () => {}, openSpread: async () => undefined, reload: async () => {}, finish: async () => ({ sheet: 0 }),
        close: async () => await backend.close() };
    },
  });
  await request('hello', { protocolVersion, hiddenPages });
  const opened = await request('openBook');
  book = opened.result?.book;
  return { opened, request, asked, sent, until, work };
}

test('with the app’s pages the book opens, is checked and exported, and Playwright is never loaded', nightly, async (t) => {
  const app = await wire(t, true);
  assert.equal(app.opened.error, undefined);
  await app.request('checkBook');
  const report = await app.until(() => app.sent.find((message) => message.event === 'checkFinished'));
  assert.equal(report.data.state, 'ready', JSON.stringify(report.data.issues));
  const exported = await app.request('exportBook');
  assert.ok(exported.result?.token, JSON.stringify(exported));
  const path = join(app.work, 'book.pdf');
  assert.equal((await app.request('commitExport', { token: exported.result.token, path })).result.saved, path);
  assert.ok(app.asked.includes('printHiddenPage'));
  assert.equal(asked, 0);
});

// The same hook, against the other host: it does bite, and the failure says what a developer needs.
test('without them Playwright is loaded, and a host where it cannot be says what is missing', async (t) => {
  const app = await wire(t, false);
  assert.ok(asked > 0);
  assert.match(app.opened.error?.message ?? '', /npx playwright-core install chromium.*Playwright is not to be loaded/s);
  assert.deepEqual(app.asked, []);
});
