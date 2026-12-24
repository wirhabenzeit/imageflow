import assert from 'node:assert/strict';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, readdir, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { PDFDocument } from 'pdf-lib';
import { createAppFrames, inlineBody, printTimeoutMs, renderPollMs } from '../mac/service/app-frames';
import type { AskApp } from '../mac/service/app-frames';
import { createNodeBackend } from '../mac/service/backend';
import { ServiceChromium, SharedChromium } from '../mac/service/chromium';
import { paperInches } from '../mac/service/pages';
import type { RenderJob, Serve } from '../mac/service/pages';
import { createSession } from '../mac/service/session';
import { mm, pdfPoints, printFormat, resolveFormat } from '../src/format';
import { renderIdleMs } from '../src/render-budget';
import { appOperations, protocolVersion, serviceOperations } from '../src/service-protocol';

// The Book check and PDF export in the native app's hidden pages (mac/service/app-frames.ts), with an app that only
// answers from a script: what the service asks of it, what it serves to a render's page, what it does with each
// answer, and that without such an app it renders in Playwright's Chromium. No browser is started.

type Asked = { op: string; params: any };
type Reply = { value?: string; failure?: 'timeout' | 'crashed' | 'closed' | 'too-large' | 'failed'; message?: string };

const ready = (more: object = {}) => ({ state: 'ready' as const, pages: 2, errors: [], warnings: [], flow: {}, anchors: [],
  units: [], template: {}, ...more });
const status = (value: object) => ({ value: JSON.stringify({ status: value }) });
const never = () => new Promise<Reply>(() => {});
const turn = () => new Promise((done) => setImmediate(done));
async function until<T>(find: () => T | undefined, what: string): Promise<T> {
  for (const end = Date.now() + 30_000; Date.now() < end;) {
    const found = find();
    if (found) return found;
    await new Promise((done) => setTimeout(done, 5));
  }
  throw new Error('Timed out waiting for ' + what + '.');
}

function scripted(answer: (op: string, params: any) => Reply | Promise<Reply>) {
  const asked: Asked[] = [];
  const ask = (async (op: string, params: any) => {
    appOperations[op as keyof typeof appOperations].params.parse(params);
    asked.push({ op, params });
    return op === 'closeHiddenPage' ? {} : await answer(op, params);
  }) as AskApp;
  return { asked, app: createAppFrames(ask), ops: () => asked.map(({ op }) => op),
    closed: () => asked.filter(({ op }) => op === 'closeHiddenPage').map(({ params }) => params.page) };
}

const job = (serve: Serve = async () => undefined, more: Partial<RenderJob> = {}): RenderJob =>
  ({ path: '/render/abc?view=check', budget: 'check', network: [], serve, ...more });
const target = { outputWidth: 200, height: 100 } as never;

test('the protocol names what a render needs of the app, and nothing else', () => {
  const open = { page: 'p', url: 'https://render/', script: '1', timeoutMs: 1000, maxLength: 10 };
  assert.equal(appOperations.openHiddenPage.params.safeParse({ ...open, network: ['https://a.example'], print: true,
    maxRequests: 100_000 }).success, true);
  assert.equal(appOperations.openHiddenPage.params.safeParse({ ...open, network: 'https://a.example' }).success, false);
  const print = { page: 'p', path: '/a.pdf', timeoutMs: 1000, paperWidthInches: 8, paperHeightInches: 6, scale: 1,
    preferCSSPageSize: true, printBackground: true };
  assert.equal(appOperations.printHiddenPage.params.safeParse(print).success, true);
  for (const key of Object.keys(print)) {
    const without: Record<string, unknown> = { ...print };
    delete without[key];
    assert.equal(appOperations.printHiddenPage.params.safeParse(without).success, false, key);
  }
  assert.equal(appOperations.printHiddenPage.params.safeParse({ ...print, margin: 1 }).success, false);
  assert.equal(appOperations.printHiddenPage.result.safeParse({ value: '' }).success, true);
  assert.equal(serviceOperations.hello.result.safeParse({ protocolVersion, printFolder: '/tmp/a' }).success, true);
  assert.equal(serviceOperations.hello.result.safeParse({ protocolVersion, printFolder: 1 }).success, false);
});

test('a render is looked at until it says it is done, and its page is closed', async () => {
  let looks = 0;
  const host = scripted(() => (++looks < 3 ? { value: JSON.stringify({ quiet: 10 }) } : status(ready({ pages: 7 }))));
  const renderer = host.app.renderer();
  const result = await renderer.renderStatus(job(undefined, { network: ['https://tiles.example'] }));
  assert.equal((result as { pages: number }).pages, 7);
  assert.deepEqual(host.ops(), ['openHiddenPage', 'evaluateHiddenPage', 'evaluateHiddenPage', 'closeHiddenPage']);
  const [opened, evaluated] = host.asked.map(({ params }) => params);
  assert.equal(opened.url, 'https://render/render/abc?view=check');
  assert.deepEqual(opened.network, ['https://tiles.example']);
  assert.equal(opened.print, false);
  assert.ok(opened.maxRequests >= 100_000, 'a book asks for every picture');
  assert.equal(evaluated.script, opened.script);
  assert.equal(evaluated.timeoutMs, renderIdleMs('check') + renderPollMs);
  await renderer.close();
});

const served = (serve: (url: URL) => Awaited<ReturnType<Serve>>): Serve => async (url) => serve(url);

test('a large body goes by a file of the page’s own, which goes with the page', async (t) => {
  const small = Buffer.alloc(inlineBody, 1), large = Buffer.alloc(inlineBody + 1, 2);
  let answer: (() => void) | undefined;
  const host = scripted(() => new Promise<Reply>((done) => { answer = () => done(status(ready())); }));
  t.after(() => host.app.dispose());
  const serve = served((url) => ({ status: 200, headers: {}, body: url.pathname === '/large' ? large : small }));
  const rendered = host.app.renderer().renderStatus(job(serve));
  const { page } = (await until(() => host.asked[0], 'the page')).params;
  const inline = await host.app.resource(page, 'https://render/small');
  assert.deepEqual(Buffer.from(inline.body!, 'base64'), small);
  assert.equal(inline.path, undefined);
  const spilled = await host.app.resource(page, 'https://render/large');
  assert.equal(spilled.body, undefined);
  assert.equal(dirname(spilled.path!), join(await host.app.folder(), page));
  assert.deepEqual(await readFile(spilled.path!), large);
  // Asked for again, under any address: the same file, not another copy. A page cannot fill the disk by asking.
  for (let i = 0; i < 20; i++) assert.equal((await host.app.resource(page, 'https://render/large?' + i)).path, spilled.path);
  assert.equal((await readdir(dirname(spilled.path!))).length, 1);
  // The folder names the service's process, so that one left by a killed service can be told from a live one's.
  assert.match(await host.app.folder(), new RegExp('imageflow-pages-' + process.pid + '-'));
  answer!();
  await rendered;
  assert.equal(existsSync(spilled.path!), false);
  await assert.rejects(host.app.resource(page, 'https://render/small'), /no such resource/);
  const folder = await host.app.folder();
  await host.app.dispose();
  assert.equal(existsSync(folder), false);
});

test('a print is asked for into the service’s folder, with Playwright’s print settings', async (t) => {
  let printed = '';
  const host = scripted(async (op, params) => {
    if (op !== 'printHiddenPage') return status(ready());
    printed = params.path;
    await writeFile(params.path, 'the pdf');
    return { value: '' };
  });
  t.after(() => host.app.dispose());
  const result = await host.app.renderer().printPdf(job(undefined, { path: '/render/abc', budget: 'export' }), undefined,
    () => target);
  assert.equal(Buffer.from(result.bytes).toString(), 'the pdf');
  assert.deepEqual(host.ops(), ['openHiddenPage', 'printHiddenPage', 'closeHiddenPage']);
  const [opened, print] = host.asked.map(({ params }) => params);
  assert.equal(opened.print, true);
  assert.equal(dirname(print.path), await host.app.folder());
  assert.equal(basename(print.path), opened.page + '.pdf');
  assert.deepEqual({ ...print, path: '', page: '' }, { page: '', path: '', timeoutMs: printTimeoutMs,
    paperWidthInches: paperInches(200), paperHeightInches: paperInches(100), scale: 1, preferCSSPageSize: true,
    printBackground: true });
  assert.equal(existsSync(printed), false, 'the printed file is read, then removed');
});

test('cancelling closes the page and leaves no printed file, whether it renders or prints', async (t) => {
  for (const during of ['openHiddenPage', 'printHiddenPage']) {
    let wrote = '';
    const host = scripted(async (op, params) => {
      if (op === during) {
        if (op === 'printHiddenPage') await writeFile(wrote = params.path, 'half');
        return await never();
      }
      return status(ready());
    });
    t.after(() => host.app.dispose());
    const cancel = new AbortController();
    const printing = host.app.renderer().printPdf(job(), cancel.signal, () => target);
    const failed = assert.rejects(printing, (error: Error) => error.name === 'AbortError', during);
    await until(() => host.asked.find(({ op }) => op === during) && (during === 'openHiddenPage' || wrote), during);
    cancel.abort();
    await failed;
    assert.deepEqual(host.closed(), [host.asked[0].params.page], during);
    if (wrote) assert.equal(existsSync(wrote), false);
    // Cancelled before it starts, nothing is asked at all.
    const before = host.asked.length;
    await assert.rejects(host.app.renderer().renderStatus(job(), cancel.signal), { name: 'AbortError' });
    assert.equal(host.asked.length, before);
  }
});

test('a render or a print that fails says so, and its page does not stay', async (t) => {
  const failure = async (answer: (op: string) => Reply) => {
    const host = scripted((op) => answer(op));
    t.after(() => host.app.dispose());
    const error = await host.app.renderer().printPdf(job(), undefined, () => target)
      .then(() => assert.fail('nothing failed'), (error: Error) => error);
    assert.deepEqual(host.closed(), [host.asked[0].params.page]);
    return error.message;
  };
  assert.match(await failure(() => ({ failure: 'timeout' })), /^Timed out rendering the book/);
  assert.match(await failure(() => ({ failure: 'crashed', message: 'x' })), /did not render: the renderer process/);
  assert.equal(await failure(() => ({ failure: 'failed', message: 'The page did not load.' })), 'The page did not load.');
  assert.equal(await failure(() => status({ state: 'error', message: 'The layout threw.' })), 'The layout threw.');
  const print = (reply: Reply) => (op: string) => (op === 'printHiddenPage' ? reply : status(ready()));
  assert.equal(await failure(print({ failure: 'timeout' })), 'Timed out printing the PDF.');
  assert.match(await failure(print({ failure: 'crashed' })), /could not be printed: the renderer process/);
  assert.equal(await failure(print({ failure: 'failed' })), 'The PDF could not be printed.');
});

test('a render that draws nothing for its budget is given up on', async (t) => {
  t.mock.timers.enable({ apis: ['Date'] });
  const host = scripted(() => {
    t.mock.timers.tick(renderPollMs);
    return { value: JSON.stringify({ quiet: 10 * renderIdleMs('check') }) };
  });
  const result = await host.app.renderer().renderStatus(job()) as { state: string; message: string };
  assert.equal(result.state, 'error');
  assert.match(result.message, /nothing finished drawing for 120 s/);
  // Quiet is counted from the start of this render, not from whatever the page last drew.
  assert.equal(host.asked.filter(({ op }) => op === 'evaluateHiddenPage').length, renderIdleMs('check') / renderPollMs);
  assert.equal(host.closed().length, 1);
});

// A book through the whole wire, with an app that plays the render's part: it asks the service for what a
// page would, answers with a status and writes a PDF of the printed size.
const format = printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5),
  ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } });
const origin = 'https://tiles.example';
const info = { id: 'isolation', version: '1', parameters: {}, formatId: 'default', formats: { default: 'Square' }, format,
  network: [origin], spreads: { one: { label: 'One', span: 'spread', parameters: {}, boxes: {}, elements: {} } } };
const declarations = JSON.stringify({ info, defaultFormatId: 'default' });
const bookStatus = ready({ template: info, units: [{ side: 'spread', spread: 'named', where: 'Spread 1' }] });

// The starter book (no folder given) has a built-in template, which alone reaches what it declares.
async function wire(t: TestContext, own: boolean, render: (page: { params: any; ask: (url: string) => Promise<any> }) => Promise<void> | void) {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-hidden-render-'));
  let session: ReturnType<typeof createSession> | undefined;
  t.after(async () => {
    await session?.close();
    await rm(work, { recursive: true, force: true });
  });
  const folder = join(work, 'Theirs.imageflow');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template/index.tsx'), `import { defineTemplate, mm, printFormat, Spread } from 'imageflow';
export default defineTemplate({ id: 'isolation', version: '1', contract: 1,
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } }),
  spreads: { one: { label: 'One', parameters: {}, render: () => <Spread /> } } });`);
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Theirs',
    template: { id: 'isolation', version: '1' }, spreads: [{ id: 'named', definition: 'one' }] }));
  await writeFile(join(folder, 'photos.json'), '{}');

  const sent: any[] = [];
  let lastID = 0;
  const reply = (id: number) => until(() => sent.find((message) => message.kind === 'response' && message.id === id), 'a reply');
  const send = (op: string, params: object = {}, book?: string) => {
    const id = ++lastID;
    session!.receive(JSON.stringify({ kind: 'request', id, op, book, params }));
    return id;
  };
  const request = (op: string, params?: object, book?: string) => reply(send(op, params, book));
  const asked: Asked[] = [];
  const answer = (id: number, result: object) => session!.receive(JSON.stringify({ kind: 'response', id, result }));
  const renders = new Set<string>();
  const host = async ({ id, op, params }: any) => {
    asked.push({ op, params });
    if (op === 'closeHiddenPage') answer(id, {});
    else if (op === 'printHiddenPage') {
      const pdf = await PDFDocument.create();
      const resolved = resolveFormat(format);
      pdf.addPage([pdfPoints(resolved.outputWidth), pdfPoints(resolved.height)]);
      await writeFile(params.path, await pdf.save());
      answer(id, { value: '' });
    } else if (params.url?.includes('view=declarations') || !params.url && !renders.has(params.page)) {
      answer(id, { value: params.url ? declarations : '{}' });
    } else {
      renders.add(params.page);
      await render({ params, ask: async (url) => await request('pageResource', { page: params.page, url }) });
      answer(id, status(bookStatus));
    }
  };
  session = createSession((line) => {
    const message = JSON.parse(line);
    sent.push(message);
    if (message.kind === 'request') void host(message).catch((error) => {
      session!.receive(JSON.stringify({ kind: 'response', id: message.id, error: { message: String(error?.stack ?? error) } }));
    });
  }, {
    openBackend: async (app) => await createNodeBackend({ userData: join(work, 'user-data'), book: own ? folder : '', edit: '', app }),
    // As the editor server does, closing it closes the book.
    startEditor: async (backend) => {
      (backend as Awaited<ReturnType<typeof createNodeBackend>>).setOrigins({ editorOrigin: 'http://editor', renderOrigin: 'http://render' });
      return { url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' },
        ready: async () => {}, select: async () => {}, openSpread: async () => undefined, reload: async () => {}, finish: async () => ({ sheet: 0 }),
        close: async () => await backend.close() };
    },
  });
  const hello = await request('hello', { protocolVersion, hiddenPages: true });
  const opened = await request('openBook');
  assert.equal(opened.error, undefined);
  const book: string = opened.result.book;
  return { session, sent, asked, work, book, opened: opened.result, send, reply, request: (op: string, params?: object) => request(op, params, book),
    printFolder: hello.result.printFolder as string };
}

test('the check and the export render in the app’s pages, which are served this render and nothing else', async (t) => {
  const served: string[] = [];
  const service = await wire(t, false, async ({ params, ask }) => {
    const id = new URL(params.url).pathname.split('/')[2];
    assert.equal(new URL(params.url).origin, 'https://render');
    assert.deepEqual(params.network, [origin], 'the origins the template declares');
    const bytes = async ({ result }: any) => (result.path ? await readFile(result.path) : Buffer.from(result.body, 'base64')).toString();
    const response = await ask(params.url);
    const document = response.result;
    assert.equal(await bytes(response), await readFile('dist/index.html', 'utf8'));
    assert.match(document.headers['content-security-policy'], new RegExp(origin));
    assert.equal(document.headers['set-cookie'], undefined);
    const text = await bytes(await ask('https://render/render/' + id + '/data'));
    assert.ok(JSON.parse(text).project.spreads.length);
    assert.doesNotMatch(text, /imageflow:\/\//);
    // A photo goes by the file that holds it.
    const photo = /https:\/\/render\/render\/[^"\\]*\/photo\/[\w-]+(?:\/\d+)?/.exec(text)![0];
    const picture = (await ask(photo)).result;
    assert.equal(picture.status, 200, photo);
    assert.equal(picture.body, undefined);
    assert.ok((await stat(picture.path)).size > 0);
    for (const other of ['https://render/render/00000000-0000-4000-8000-000000000000/data', 'https://render/render/' + id + '/../x/data',
      'https://render/render/' + id + '/data/extra', 'https://render/render/' + id + '/nothing', 'https://render/',
      'https://render/assets/..%2findex.html', 'https://render/api/invoke', 'https://render/render/' + id + '/photo/..%2F..%2Fx']) {
      assert.match((await ask(other)).error.message, /no such resource/, other);
    }
    served.push(id);
  });
  assert.ok((await stat(service.printFolder)).isDirectory());

  const report = (await service.request('checkBook')).result;
  assert.equal(report.state, 'ready', JSON.stringify(report.issues));
  assert.equal(served.length, 1);
  // Without the app's own check of the types nothing is said of them; with it, its findings come first, as the entries of the Node type check are.
  const isOfTypes = ({ code }: { code: string }) => code.startsWith('typescript-');
  assert.ok(!report.issues.some(isOfTypes));
  const types = { total: 70, findings: [{ code: 'typescript-error', message: 'Wrong.', typescriptCode: 2322, path: 'template/index.tsx', line: 3, column: 5 }] };
  const typed = (await service.request('checkBook', { types })).result;
  assert.equal(typed.state, 'ready');
  assert.deepEqual(typed.issues, [{ code: 'typescript-error', stage: 'template', severity: 'error', message: 'Wrong.', details: { typescriptCode: 2322 },
    location: { path: 'template/index.tsx', line: 3, column: 5 } }, ...report.issues]);
  assert.deepEqual((await service.request('checkBook', { types: { total: 0, findings: [] } })).result.issues, report.issues);
  served.splice(1);

  const exported = await service.request('exportBook');
  assert.equal(exported.error, undefined);
  assert.ok(exported.result.token, JSON.stringify(exported.result));
  assert.equal(served.length, 2);
  assert.notEqual(served[0], served[1]);
  const path = join(service.work, 'book.pdf');
  assert.equal((await service.request('commitExport', { token: exported.result.token, path })).result.saved, path);
  assert.equal((await PDFDocument.load(await readFile(path))).getPageCount(), 1);
  assert.ok(service.sent.some((message) => message.event === 'exportProgress' && /Rendering spreads/.test(message.data.text)));
  // A finished render is served no longer.
  const page = service.asked.find(({ params }) => params.url?.includes('view=check'))!.params;
  assert.match((await service.request('pageResource', { page: page.page, url: page.url })).error.message, /no such resource/);
  await service.session.close();
  assert.equal(existsSync(service.printFolder), false, 'the service removes its folder');
});

test('cancelling an export closes its page, and the next one succeeds', async (t) => {
  let hold = true;
  const service = await wire(t, true, async ({ params }) => {
    assert.deepEqual(params.network, [], 'a template nothing trusts reaches nothing');
    if (hold) await new Promise(() => {});
  });
  const exporting = service.send('exportBook', {}, service.book);
  const page = (await until(() => service.asked.find(({ params }) => params.print), 'the export’s page')).params.page;
  service.session.receive(JSON.stringify({ kind: 'cancel', id: exporting }));
  assert.deepEqual((await service.reply(exporting)).result, { cancelled: true });
  assert.ok(service.asked.some(({ op, params }) => op === 'closeHiddenPage' && params.page === page));
  assert.equal(service.asked.some(({ op }) => op === 'printHiddenPage'), false);
  hold = false;
  assert.ok((await service.request('exportBook')).result.token);
});

test('cancelling a check closes its page and ends its wait, and the next one has a report', async (t) => {
  let hold = true;
  const service = await wire(t, true, async () => { if (hold) await new Promise(() => {}); });
  const checks = () => service.asked.filter(({ op, params }) => op === 'openHiddenPage' && params.url.includes('view=check'));
  const first = service.send('checkBook', {}, service.book);
  const page = (await until(() => checks()[0], 'the check’s page')).params.page;
  // This one waits for the first, and is not wanted either.
  const waiting = service.send('checkBook', {}, service.book);
  service.session.receive(JSON.stringify({ kind: 'cancel', id: waiting }));
  service.session.receive(JSON.stringify({ kind: 'cancel', id: first }));
  for (const id of [first, waiting]) assert.match((await service.reply(id)).error.message, /was stopped/);
  assert.ok(service.asked.some(({ op, params }) => op === 'closeHiddenPage' && params.page === page));
  hold = false;
  assert.equal((await service.request('checkBook')).result.state, 'ready');
  assert.equal(checks().length, 2);
});

test('without an app that hosts pages, the check renders in Playwright’s Chromium', async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-hidden-fallback-'));
  let backend: Awaited<ReturnType<typeof createNodeBackend>> | undefined;
  t.after(async () => {
    await backend?.close();
    await rm(work, { recursive: true, force: true });
  });
  t.mock.method(SharedChromium.prototype, 'warm', () => {});
  t.mock.method(ServiceChromium.prototype, 'openDeclarations', async () =>
    ({ declarations, alive: () => true, close: async () => {}, titles: async () => '{}' }));
  const rendered: string[] = [];
  t.mock.method(ServiceChromium.prototype, 'renderStatus', async (url: string) => {
    rendered.push(url);
    return bookStatus;
  });
  backend = await createNodeBackend({ userData: join(work, 'user-data'), book: '', edit: '' });
  backend.setOrigins({ editorOrigin: 'http://editor', renderOrigin: 'http://127.0.0.1:1', secret: 's', cookieName: 'c' });
  assert.equal(((await backend.call('check', [{ op: 'run' }])) as { value: any }).value.state, 'ready');
  assert.equal(rendered.length, 1);
  assert.match(rendered[0], /^http:\/\/127\.0\.0\.1:1\/render\/[a-f0-9-]{36}\?view=check$/);
});

test('a preview’s page is served its render, the editor’s photos and the picture cache, and nothing else', async (t) => {
  const service = await wire(t, false, () => {});
  const sheet = new URL(/http:\/\/render\/render\/[a-f0-9-]{36}\?view=sheet&spread=[^"]+/.exec(JSON.stringify(service.opened))![0]);
  const id = sheet.pathname.split('/')[2];
  const page = 'preview-1';
  for (const url of ['https://render/render/' + id + '?view=sheet', 'http://elsewhere/render/' + id + '?view=sheet',
    'http://render/render/' + id + '?view=check', 'http://render/render/' + id + '/data?view=sheet', 'nonsense']) {
    assert.match((await service.request('preparePreview', { page, url })).error.message, /no preview/, url);
  }
  assert.match((await service.request('preparePreview', { page,
    url: 'http://render/render/00000000-0000-4000-8000-000000000000?view=sheet' })).error.message, /book changed/);

  const prepared = (await service.request('preparePreview', { page, url: sheet.href })).result;
  assert.equal(prepared.url, 'https://render' + sheet.pathname + sheet.search);
  assert.deepEqual(prepared.network, [origin], 'the origins the template declares');
  const resource = async (url: string, more: object = {}, at = page) => await service.request('pageResource', { page: at, url, ...more });
  const bytes = async ({ result }: any) => result.path ? await readFile(result.path) : Buffer.from(result.body, 'base64');

  assert.equal((await resource(prepared.url)).result.status, 200);
  const data = (await bytes(await resource('https://render/render/' + id + '/data'))).toString();
  assert.ok(JSON.parse(data).project.spreads.length);
  // The photos under the URLs the editor's frames use, each by the file that holds it.
  const photo = /https:\/\/render\/render\/photos\/[^"\\]+/.exec(data)![0];
  const picture = (await resource(photo)).result;
  assert.equal(picture.status, 200, photo);
  assert.ok((await stat(picture.path)).size > 0);

  // The built scripts say where the origins are, as the render server's do: the render posts to the window around it,
  // which a preview's page is itself, and an origin of Electron's scheme would be refused.
  const scripts = await readdir('dist/assets');
  const desktop = scripts.find((name) => /^desktop-.*\.js$/.test(name))!;
  const script = (await bytes(await resource('https://render/assets/' + desktop))).toString();
  assert.match(script, /"http:\/\/editor\/"/);
  assert.doesNotMatch(script, /\+"[:]\/\/editor\/"/);

  // A drawn picture goes into the book's cache by a file of the service's folder, and nothing else does.
  const stored = 'https://render/render/' + id + '/picture/' + 'ab'.repeat(32);
  assert.equal((await resource(stored)).result.status, 404);
  const png = Buffer.from('89504e470d0a1a0a0000000d4948445200000001000000010806000000', 'hex');
  const upload = join(service.printFolder, 'a-1.upload');
  await writeFile(upload, png);
  assert.equal((await resource(stored, { upload, type: 'image/png' })).result.status, 204);
  assert.deepEqual(await bytes(await resource(stored)), png);
  const elsewhere = join(service.work, 'b.upload');
  await writeFile(elsewhere, png);
  const named = join(service.printFolder, 'c.pdf');
  await writeFile(named, png);
  for (const path of [elsewhere, named, service.printFolder + '/../b.upload'])
    assert.match((await resource(stored, { upload: path, type: 'image/png' })).error.message, /no such upload/, path);
  for (const url of [prepared.url, 'https://render/render/' + id + '/data', photo])
    assert.match((await resource(url, { upload, type: 'image/png' })).error.message, /no such resource/, url);
  for (const other of ['https://render/render/00000000-0000-4000-8000-000000000000/data', 'https://render/api/invoke',
    'https://render/render/' + id + '/picture/short', 'http://editor/', 'http://render/render/' + id + '/data'])
    assert.match((await resource(other)).error.message, /no such resource/, other);

  await service.request('releasePreview', { page });
  assert.match((await resource(prepared.url)).error.message, /no such resource/);
});
