import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import type { OpenProject } from '../desktop/project';
import { createAppFrames } from '../mac/service/app-frames';
import type { AskApp } from '../mac/service/app-frames';
import { createNodeBackend } from '../mac/service/backend';
import { TemplateTimeout } from '../mac/service/pages';
import { createSession } from '../mac/service/session';
import { chooseFormat, defaultFormatId, defineTemplate, templateInfo, templateSchema } from '../src/template';
import type { TemplateDeclaration } from '../src/template';
import { createTemplateReader, maxReply, templateFault } from '../mac/service/template-reader';
import { mm, printFormat } from '../src/format';
import { appOperations, protocolVersion, serviceOperations } from '../src/service-protocol';

// Templates read in the native app's hidden pages (mac/service/app-frames.ts), with an app that only answers from a
// script: what the service asks of it, what it serves to a page, and what it makes of each answer. No browser.

const info = { id: 'isolation', version: '1', parameters: {}, formatId: 'default', formats: { default: 'Square' },
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5),
    ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } }),
  spreads: { one: { label: 'Scripted', span: 'spread', parameters: {}, boxes: {}, elements: {} } } };
const declared = { value: JSON.stringify({ info, defaultFormatId: 'default' }) };

type Asked = { op: string; params: any };
type Reply = { value?: string; failure?: 'timeout' | 'crashed' | 'closed' | 'too-large' | 'failed'; message?: string };

/** An app that records what it is asked and answers each job with what `answer` returns. */
function scripted(answer: (op: string, params: any) => Reply | Promise<Reply>) {
  const asked: Asked[] = [];
  const ask = (async (op: string, params: any) => {
    asked.push({ op, params });
    return op === 'closeHiddenPage' ? {} : await answer(op, params);
  }) as AskApp;
  return { asked, app: createAppFrames(ask), ops: () => asked.map(({ op }) => op),
    closed: () => asked.filter(({ op }) => op === 'closeHiddenPage').map(({ params }) => params.page) };
}

/** As much of a loaded book as the reader reads, and a built app to serve. */
async function fixture(t: TestContext) {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-hidden-'));
  t.after(() => rm(work, { recursive: true, force: true }));
  const dist = join(work, 'dist');
  await mkdir(join(dist, 'assets'), { recursive: true });
  await writeFile(join(dist, 'index.html'), '<!doctype html>');
  await writeFile(join(dist, 'assets/render-1.js'), '//');
  await writeFile(join(work, 'secret'), 'not for a page');
  const book = () => ({ templateHash: 'hash1', photos: new Map(), texts: {}, files: {}, sources: {},
    project: { title: 'Theirs', spreads: [{ id: 'named', definition: 'one' }] },
    assets: { files: new Map([['template.js', Buffer.from('export default 1')]]), urls: {}, pictureScopes: {} } }) as unknown as OpenProject;
  return { work, dist, book };
}

test('the protocol names the hidden-page messages and refuses anything else in them', () => {
  assert.equal(serviceOperations.hello.params.safeParse({ protocolVersion, hiddenPages: true }).success, true);
  assert.equal(serviceOperations.hello.params.safeParse({ protocolVersion }).success, true);
  assert.equal(serviceOperations.hello.params.safeParse({ protocolVersion, hiddenPages: 'yes' }).success, false);
  const job = { page: 'p', script: '1', timeoutMs: 1000, maxLength: 10 };
  assert.equal(appOperations.openHiddenPage.params.safeParse({ ...job, url: 'https://render/' }).success, true);
  assert.equal(appOperations.openHiddenPage.params.safeParse(job).success, false, 'a page to open needs its URL');
  assert.equal(appOperations.evaluateHiddenPage.params.safeParse(job).success, true);
  assert.equal(appOperations.evaluateHiddenPage.params.safeParse({ ...job, url: 'https://render/' }).success, false);
  assert.equal(appOperations.closeHiddenPage.params.safeParse({ page: 'p' }).success, true);
  assert.equal(appOperations.openHiddenPage.result.safeParse({ failure: 'crashed', message: 'gone' }).success, true);
  assert.equal(appOperations.openHiddenPage.result.safeParse({ failure: 'bored' }).success, false);
  assert.equal(serviceOperations.pageResource.params.safeParse({ page: 'p', url: 'https://render/' }).success, true);
  assert.equal(serviceOperations.pageResource.result.safeParse({ status: 200, headers: {}, path: '/a' }).success, true);
  assert.equal(serviceOperations.pageResource.result.safeParse({ status: 200, headers: { a: 1 }, body: '' }).success, false);
});

test('a page is served the built app and its own book’s template, and nothing else', async (t) => {
  const { dist, book } = await fixture(t);
  const refused = async (page: string, url: string) =>
    await assert.rejects(app.resource(page, url), /no such resource/, url);
  let served = false;
  const { app } = scripted(async (op, { page, url }) => {
    const id = new URL(url).pathname.split('/')[2];
    assert.equal(url, 'https://render/render/' + id + '?view=declarations');

    const document = await app.resource(page, url);
    assert.equal(document.path, join(dist, 'index.html'));
    assert.equal(document.body, undefined);
    assert.match(document.headers['content-security-policy'], /default-src 'none'; script-src 'self';/);
    assert.match(document.headers['content-security-policy'], /frame-ancestors 'none'/);
    assert.equal(document.headers['x-content-type-options'], 'nosniff');
    assert.deepEqual((await app.resource(page, 'https://render/assets/render-1.js')).path, join(dist, 'assets/render-1.js'));
    for (const name of [id, 'hash1']) {
      const script = await app.resource(page, 'https://render/render/' + name + '/template/template.js');
      assert.equal(Buffer.from(script.body!, 'base64').toString(), 'export default 1');
      assert.equal(script.headers['content-type'], 'text/javascript');
    }
    const data = await app.resource(page, 'https://render/render/' + id + '/data');
    assert.equal(JSON.parse(Buffer.from(data.body!, 'base64').toString()).project.title, 'Theirs');

    for (const other of [
      'https://example.com/', 'http://render/render/' + id, 'https://render:8443/render/' + id, 'https://render/',
      'https://render/index.html', 'https://render/assets/', 'https://render/assets/missing.js',
      'https://render/assets/../../secret', 'https://render/assets/%2e%2e%2f%2e%2e%2fsecret',
      'https://render/assets/..%2findex.html', 'https://render/assets/.hidden',
      'https://render/render/' + id + '/template/..%2F..%2Fsecret', 'https://render/render/' + id + '/template/missing.js',
      'https://render/render/' + id + '/template/%', 'https://render/render/another/template/template.js',
      'https://render/render/' + id + '/photo/1',
    ]) await refused(page, other);
    await refused('another page', url);
    served = true;
    return declared;
  });
  const reader = createTemplateReader({ frames: app.frames(), dist });
  assert.equal((await reader.info(book())).spreads.one.label, 'Scripted');
  assert.equal(served, true);
  await reader.close();
});

test('a kept page names the sheets of later revisions, and takes its book’s values as data', async (t) => {
  const { dist, book } = await fixture(t);
  const scripts: string[] = [];
  const { app, ops, closed, asked } = scripted((op, { script }) => {
    scripts.push(script);
    return op === 'openHiddenPage' ? declared : { value: JSON.stringify({ named: 'May', other: 'not in this book' }) };
  });
  const reader = createTemplateReader({ frames: app.frames(), dist });
  const loaded = book();
  loaded.texts = JSON.parse('{"__proto__":{"a":1}}');
  assert.deepEqual(await reader.titles(loaded), { named: 'May' });
  assert.deepEqual(await reader.titles(book()), { named: 'May' });
  assert.deepEqual(ops(), ['openHiddenPage', 'evaluateHiddenPage', 'evaluateHiddenPage']);
  assert.equal(new Set(asked.map(({ params }) => params.page)).size, 1);
  assert.match(scripts[1], /^JSON\.stringify\(window\.imageflowSheetTitles\(JSON\.parse\(".*"\)\)\)$/s);
  assert.equal(asked[1].params.maxLength, maxReply);
  await reader.close();
  assert.deepEqual(closed(), [asked[0].params.page]);
  await assert.rejects(app.resource(asked[0].params.page, 'https://render/assets/render-1.js'), /no such resource/);
});

test('a kept page is sent the photos and texts again only when they changed', async (t) => {
  const { dist, book } = await fixture(t);
  let failing = false;
  const sent: any[] = [];
  const { app } = scripted((op, { script }) => {
    if (op === 'openHiddenPage') return declared;
    // As the page reads it: the argument is a JavaScript string of the JSON.
    sent.push(JSON.parse(JSON.parse(/JSON\.parse\((".*")\)\)\)$/s.exec(script)![1])));
    return failing ? { failure: 'failed', message: 'A title that throws.' } : { value: '{}' };
  });
  const reader = createTemplateReader({ frames: app.frames(), dist });
  t.after(() => reader.close());
  const photo = (more: object = {}) => ({ width: 3, height: 2, title: 'One', location: { latitude: 1, longitude: 2 }, key: 'k', ...more });
  const revision = (change: (book: any) => void = () => {}) => {
    const next = book() as any;
    next.photos = new Map([['a', photo()], ['b', photo()]]);
    next.texts = { t: 'Text' };
    next.files = { f: { name: 'f.gpx', extension: '.gpx', text: 'x' } };
    next.sources = { 'photo:a': { state: 'available' } };
    change(next);
    return next as OpenProject;
  };
  const keys = async (next: OpenProject) => { await reader.titles(next).catch(() => {}); return 'photos' in sent.at(-1) ? 'whole' : Object.keys(sent.at(-1)).join(); };
  assert.equal(await keys(revision()), 'whole');
  assert.equal(await keys(revision(({ project }) => { project.title = 'Another'; })), 'project');
  assert.equal(sent.at(-1).project.title, 'Another');
  assert.equal(await keys(revision(({ photos }) => { photos.get('a').key = 'another rendition'; })), 'project');
  for (const change of [
    ({ photos }: any) => { photos.get('b').caption = 'New'; },
    ({ photos }: any) => { photos.get('b').location = { latitude: 1, longitude: 3 }; },
    ({ photos }: any) => { photos.delete('b'); },
    (next: any) => { next.photos = new Map([...next.photos].reverse()); },
    ({ texts }: any) => { texts.t = 'Other text'; },
    ({ texts }: any) => { texts.u = 'More'; },
    ({ files }: any) => { files.f.text = 'y'; },
    ({ sources }: any) => { sources['photo:a'].state = 'missing'; },
  ]) {
    assert.equal(await keys(revision(change)), 'whole', change.toString());
    assert.equal(await keys(revision(change)), 'project');
    assert.equal(await keys(revision()), 'whole');
  }
  // What a page that failed still holds is not known.
  failing = true;
  assert.equal(await keys(revision()), 'project');
  failing = false;
  assert.equal(await keys(revision()), 'whole');
});

test('the declarations of a template’s default format are read whatever format a book chose', async (t) => {
  const { dist, book } = await fixture(t);
  const format = (label: string, width: number) => printFormat({ label, trim: { width: mm(width), height: mm(100) }, bleed: mm(0), safe: mm(5), ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } });
  // Layouts in an order of their own, which counts.
  const declare = (formats: object) => templateSchema.parse(defineTemplate({ id: 'isolation', version: '1', contract: 1, ...formats,
    spreads: { z: { label: 'Z', render: () => null }, a: { label: 'A', render: () => null }, m: { label: 'M', render: () => null } } } as TemplateDeclaration)) as Parameters<typeof chooseFormat>[0];
  const large = format('Large', 300), small = format('Small', 100);
  let declared = declare({ formats: { large, small }, defaultFormat: 'small' });
  // The page: it loads the template for the book it is served, as src/render.tsx does.
  const { app, ops } = scripted(async (_op, { page, url }) => {
    const data = await app.resource(page, new URL(url).origin + new URL(url).pathname + '/data');
    const { project } = JSON.parse(Buffer.from(data.body!, 'base64').toString());
    return { value: JSON.stringify({ info: templateInfo(chooseFormat(declared, project.format)), defaultFormatId: defaultFormatId(declared) }) };
  });
  const reader = createTemplateReader({ frames: app.frames(), dist });
  t.after(() => reader.close());
  const loaded = (templateHash: string, chosen?: string) => {
    const next = book();
    return { ...next, templateHash, project: { ...next.project, ...(chosen ? { format: chosen } : {}) } } as OpenProject;
  };
  const chose = loaded('two', 'large');
  assert.equal((await reader.info(chose)).formatId, 'large');
  const defaults = await reader.defaults(chose);
  assert.equal(defaults.defaultFormatId, 'small');
  assert.equal(JSON.stringify(defaults.info), JSON.stringify(templateInfo(chooseFormat(declared))));
  assert.deepEqual([defaults.info.formatId, Object.keys(defaults.info.spreads)], ['small', ['z', 'a', 'm']]);
  assert.deepEqual(ops(), ['openHiddenPage', 'openHiddenPage', 'closeHiddenPage'], 'the page for them is not kept');
  // Later states of the book open no page for the same template.
  await reader.defaults(loaded('two', 'large'));
  assert.equal(ops().length, 3);

  declared = declare({ formats: { large, small } });
  assert.equal((await reader.defaults(loaded('first', 'small'))).defaultFormatId, 'large', 'without a default, the first');
  declared = declare({ format: small });
  const only = await reader.defaults(loaded('one', 'large'));
  assert.deepEqual([only.defaultFormatId, only.info.formatId], ['default', 'default']);
});

test('what the app answers for a page becomes the same kind of failure as Playwright’s pages have', async (t) => {
  const { dist, book } = await fixture(t);
  const failing = async (reply: Reply) => {
    let next: Reply = reply;
    const host = scripted(() => next);
    const reader = createTemplateReader({ frames: host.app.frames(), dist });
    const loaded = book();
    const error = await reader.info(loaded).then(() => assert.fail('nothing was refused'), (error: Error) => error);
    next = declared;
    // A failure that says nothing about the book is tried again; the template's own is not.
    const again = await reader.info(loaded).then(() => 'read again', () => 'same answer');
    return { error, again, host };
  };
  const timeout = await failing({ failure: 'timeout' });
  assert.ok(timeout.error instanceof TemplateTimeout);
  assert.match(timeout.error.message, /did not finish within 30 s/);
  assert.equal(templateFault(timeout.error), true);
  assert.equal(timeout.again, 'same answer');
  for (const [failure, message] of [['crashed', 'The page’s renderer process ended.'], ['closed', 'The page was closed.'],
    ['failed', 'The page did not load.']] as const) {
    const failed = await failing({ failure, message });
    assert.equal(failed.error.message, message);
    assert.equal(templateFault(failed.error), false);
    assert.equal(failed.again, 'read again');
    assert.equal(failed.host.closed()[0], failed.host.asked[0].params.page, 'the failed page is closed');
  }
  // Refused by the app unread, or sent over the limit anyway.
  for (const reply of [{ failure: 'too-large' } as const, { value: '"' + 'x'.repeat(maxReply) + '"' }]) {
    const large = await failing(reply);
    assert.equal(large.error.message, 'The template reported more than the service reads.');
    assert.equal(templateFault(large.error), false);
  }
  // A reply is checked like any other input from the book.
  for (const [value, expected] of [
    [JSON.stringify({ info: { ...info, network: ['https://a.example; script-src *'] }, defaultFormatId: 'default' }), /Template → network/],
    [JSON.stringify({ error: 'It does not load.' }), /It does not load/],
  ] as const) {
    const invalid = await failing({ value });
    assert.match(invalid.error.message, expected);
    assert.equal(templateFault(invalid.error), true);
    assert.equal(invalid.host.closed().length, 1);
  }
  for (const value of ['{"info":{"__proto__":{}}}', 'not JSON', '{"info":1,"error":"both"}']) {
    const invalid = await failing({ value });
    assert.equal(templateFault(invalid.error), false, value);
  }
});

test('sheet names that do not come in time, or whose renderer ends, lose the page and not the declarations', async (t) => {
  const { dist, book } = await fixture(t);
  for (const [failure, expected] of [['timeout', /Timed out naming the sheets/], ['crashed', /gave no answer/]] as const) {
    let next: Reply = { failure };
    const host = scripted((op) => (op === 'openHiddenPage' ? declared : next));
    const reader = createTemplateReader({ frames: host.app.frames(), dist });
    const loaded = book();
    await assert.rejects(reader.titles(loaded), (error: Error) => expected.test(error.message) && !templateFault(error));
    assert.equal(host.closed().length, 1);
    assert.equal((await reader.info(loaded)).id, 'isolation');
    next = { value: '{}' };
    assert.deepEqual(await reader.titles(loaded), {});
    assert.equal(host.ops().filter((op) => op === 'openHiddenPage').length, 2, 'a new page');
    await reader.close();
  }
});

test('closing a book’s pages fails what waits for them, leaves other books’, and an app that never answers is given up on',
  async (t) => {
    const { dist, book } = await fixture(t);
    let answer = false;
    const host = scripted(() => (answer ? declared : new Promise<Reply>(() => {})));
    const first = host.app.frames(), second = host.app.frames();
    const serve = async () => undefined;
    const timers = () => process.getActiveResourcesInfo().filter((kind) => kind === 'Timeout').length;
    const before = timers();
    const waiting = assert.rejects(first.openDeclarations('https://render/a', serve), /renderer is closed/);
    answer = true;
    const other = await second.openDeclarations('https://render/b', serve);
    await first.close();
    await waiting;
    assert.equal(timers(), before, 'no limit’s timer is left to hold the service’s process open');
    await assert.rejects(first.openDeclarations('https://render/c', serve), /renderer is closed/);
    assert.equal(other.alive(), true);
    assert.deepEqual(host.closed(), [host.asked[0].params.page]);
    await second.close();
    assert.equal(other.alive(), false);

    answer = false;
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const reader = createTemplateReader({ frames: host.app.frames(), dist });
    const unanswered = assert.rejects(reader.info(book()), /did not answer/);
    // The reader stats no file and waits for nothing before it asks; the timer is set by the next turn.
    await new Promise((done) => setImmediate(done));
    t.mock.timers.tick(30_000 + 10_000);
    await unanswered;
  });

// One book opened through the whole wire: the service asks for the page while `openBook` is in flight, serves it, and
// reads the sidebar's names out of it. A service whose app hosts no pages is given none to read in.
test('a service whose app hosts hidden pages reads its book’s template there', async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-hidden-book-'));
  let backend: Awaited<ReturnType<typeof createNodeBackend>> | undefined;
  t.after(async () => {
    await backend?.close();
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
  let appAsks = 0;
  const served: Record<string, number> = {};
  const answerApp = (id: number, result: object) => session.receive(JSON.stringify({ kind: 'response', id, result }));
  const request = async (op: string, params: object = {}, book?: string) => {
    const id = 1000 + ++appAsks;
    session.receive(JSON.stringify({ kind: 'request', id, op, book, params }));
    for (;;) {
      const reply = sent.find((message) => message.kind === 'response' && message.id === id);
      if (reply) return reply;
      await new Promise((done) => setImmediate(done));
    }
  };
  /** The app: asks for the page's document before it answers, as a page load does. */
  const host = async ({ id, op, params }: any) => {
    if (op === 'openHiddenPage') {
      const document = await request('pageResource', { page: params.page, url: params.url });
      served[op] = document.result.status;
      assert.equal(await readFile(document.result.path, 'utf8'), await readFile('dist/index.html', 'utf8'));
      answerApp(id, declared);
    } else {
      answerApp(id, op === 'closeHiddenPage' ? {} : { value: '{"named":"From the app"}' });
    }
  };
  const session = createSession((line) => {
    const message = JSON.parse(line);
    sent.push(message);
    if (message.kind === 'request') void host(message);
  }, {
    openBackend: async (app) => {
      assert.ok(app, 'the app said it hosts pages');
      return (backend = await createNodeBackend({ userData: join(work, 'user-data'), book: folder, edit: '', app }));
    },
    startEditor: async () => ({ url: 'http://editor/', cookieName: 'session', origins: { render: 'http://render' },
      ready: async () => {}, select: async () => {}, openSpread: async () => undefined, reload: async () => {}, finish: async () => ({ sheet: 0 }),
      close: async () => {} }),
  });
  // The session's close removes the folder it named in the reply.
  t.after(() => session.close());
  await request('hello', { protocolVersion, hiddenPages: true });
  const opened = await request('openBook');
  assert.equal(opened.error, undefined);
  const state = await request('getSidebar', { sheet: 0 }, opened.result.book);
  assert.equal(state.error, undefined);
  assert.match(JSON.stringify(state.result), /From the app/);
  assert.equal(served.openHiddenPage, 200);

  for (const hiddenPages of [false, undefined]) {
    let given: unknown = 'not opened';
    const other = createSession((line) => sent.push(JSON.parse(line)), {
      openBackend: async (app) => { given = app; throw new Error('Far enough.'); },
      startEditor: async () => assert.fail('no editor'),
    });
    const log = console.error;
    console.error = () => {};
    try {
      other.receive(JSON.stringify({ kind: 'request', id: 1, op: 'hello', params: { protocolVersion, hiddenPages } }));
      other.receive(JSON.stringify({ kind: 'request', id: 2, op: 'openBook', params: {} }));
      while (given === 'not opened') await new Promise((done) => setImmediate(done));
    } finally {
      console.error = log;
    }
    assert.equal(given, undefined);
  }
});
