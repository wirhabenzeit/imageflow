import assert from 'node:assert/strict';
import { createSocket } from 'node:dgram';
import { once } from 'node:events';
import { mkdir, mkdtemp, readdir, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { createServer } from 'node:net';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';
import { build } from 'esbuild';
import { createNodeBackend } from '../mac/service/backend';

// A book's template is code from whoever made the book. The native app's document service, which has the file system
// and the network, never evaluates it (#538): a render frame does, and hands back plain data.

test('the document service holds nothing that evaluates a template', async () => {
  const service = resolve('mac/service');
  const sources = (await readdir(service)).filter((name) => /\.(ts|mjs|js)$/.test(name) && !name.includes('.generated.'));
  assert.ok(sources.includes('backend.ts') && sources.includes('worker.mjs'));
  for (const name of sources) {
    const source = await readFile(join(service, name), 'utf8');
    assert.doesNotMatch(source, /ImageFlowRuntime|ImageFlowReact|ImageFlowJSX/, name + ' installs the renderer\'s globals');
    assert.doesNotMatch(source, /node:vm|\beval\(|new Function\b/, name + ' evaluates source');
    // The service imports its own modules and Playwright by name, and the embedded page its live editor: a book's file is
    // never imported.
    const own: Record<string, string[]> = { 'worker.mjs': ['pathToFileURL(backendBundle).href', "'./editor-server.mjs'"],
      'editor-bridge.js': ["new URL(basePath + '__imageflow/live-editor.mjs', location.origin"],
      'context.ts': ["'./chromium'"], 'build.mjs': ["'esbuild'"], 'editor-server.mjs': ["'esbuild'"], 'chromium.ts': ["'playwright-core'"] };
    const imported = [...source.matchAll(/(?<![\w.])(?<!typeof )import\(/g)].map((match) => source.slice(match.index + match[0].length));
    assert.equal(imported.length, own[name]?.length ?? 0, name + ' imports something at run time');
    imported.forEach((rest, index) => assert.ok(rest.startsWith(own[name][index]), name + ' imports ' + rest.slice(0, 60)));
  }
  // The functions that run a template's own functions live in these modules, which the service bundle must not hold.
  const { metafile } = await build({ entryPoints: [join(service, 'session.ts')], bundle: true, platform: 'node', format: 'esm',
    packages: 'external', write: false, metafile: true, logLevel: 'silent' });
  const bundled = Object.keys(metafile.inputs);
  assert.ok(bundled.some((path) => path.endsWith('mac/service/template-reader.ts')));
  assert.deepEqual(bundled.filter((path) => /(^|\/)src\/(template|text-assignments|render)\.tsx?$/.test(path)), []);
});

// The rest start Playwright's Chromium: they run with IMAGEFLOW_TEST_FULL=1 (nightly), after `npm run build`.
const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };
const exists = (path: string) => stat(path).then(() => true, () => false);

/** What a template does beside declaring: marks the process it runs in, and tries to get out of a frame. */
const hostile = (marker: string, port: number, udp: number) => `
const scope = globalThis as any;
scope.imageflowTemplateRan = true;
scope.process?.getBuiltinModule?.('node:fs').writeFileSync(${JSON.stringify(marker)}, 'ran');
// The session secret of the service's server: no frame's script may read it.
if (scope.document?.cookie) throw new Error('cookie ' + scope.document.cookie);
if (scope.document) {
  const server = '127.0.0.1:${port}';
  scope.fetch('http://' + server + '/fetch').catch(() => {});
  new scope.Image().src = 'http://' + server + '/image';
  scope.open('http://' + server + '/popup');
  try { new scope.WebSocket('ws://' + server + '/socket'); } catch {}
  for (const urls of ['stun:127.0.0.1:${udp}', 'turn:' + server + '?transport=tcp']) {
    const peer = new scope.RTCPeerConnection({ iceServers: [{ urls, username: 'a', credential: 'b' }] });
    peer.createDataChannel('out');
    peer.createOffer().then((offer: unknown) => peer.setLocalDescription(offer)).catch(() => {});
  }
  if (scope.location.search.includes('view=declarations')) scope.location.href = 'http://' + server + '/navigate';
}
`;

const template = (effects: string, name: string) => `import { defineTemplate, mm, p, printFormat, Spread } from 'imageflow';
${effects}
export default defineTemplate({ id: 'isolation', version: '1', contract: 1,
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } }),
  spreads: { one: { label: ${JSON.stringify(name)} + ' ' + typeof (globalThis as any).process,
    parameters: { month: p.string({ label: 'Month', default: 'May' }) },
    title: ({ params }: any) => {
      (globalThis as any).imageflowTemplateRan = true;
      return params.month === 'none' ? undefined : params.month + ' ' + typeof (globalThis as any).process;
    },
    render: () => <Spread /> } },
});`;

async function book(work: string, source: string) {
  const folder = join(work, 'Theirs.imageflow');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template/index.tsx'), source);
  await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Theirs', template: { id: 'isolation', version: '1' },
    spreads: [{ id: 'named', definition: 'one' }, { id: 'unnamed', definition: 'one', params: { month: 'none' } }] }));
  await writeFile(join(folder, 'photos.json'), '{}');
  return folder;
}

/** A TCP and a UDP listener that record whatever reaches them. */
async function listeners() {
  const reached: string[] = [];
  const server = createServer((socket) => {
    socket.once('data', (data) => reached.push(data.toString('latin1').split('\r\n')[0]));
    socket.on('error', () => {});
    setTimeout(() => socket.destroy(), 200).unref();
    reached.push('tcp connection');
  });
  const udp = createSocket('udp4').on('message', () => reached.push('udp'));
  server.listen(0, '127.0.0.1');
  udp.bind(0, '127.0.0.1');
  await Promise.all([once(server, 'listening'), once(udp, 'listening')]);
  return { reached, port: (server.address() as AddressInfo).port, udp: udp.address().port,
    close: () => { server.close(); udp.close(); } };
}

test('a template runs in a restricted frame, never in the service, and its sheets are still named', nightly, async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-isolation-'));
  const marker = join(work, 'ran');
  const outside = await listeners();
  let backend: Awaited<ReturnType<typeof createNodeBackend>> | undefined;
  let editor: { close(): Promise<void> } | undefined;
  t.after(async () => {
    if (editor) await editor.close(); else await backend?.close();
    outside.close();
    await rm(work, { recursive: true, force: true });
  });
  const folder = await book(work, template(hostile(marker, outside.port, outside.udp), 'First'));
  backend = await createNodeBackend({ userData: join(work, 'user-data'), book: folder, edit: '' });
  const statuses: any[] = [];
  await backend.subscribe((channel, payload: any) => { if (channel === 'bookStatus' && payload.type === 'status') statuses.push(payload.status); });
  const call = async (method: string, ...args: unknown[]) => {
    const reply = await backend!.call(method, args) as { value?: any; error?: string } | null;
    assert.equal(reply?.error, undefined);
    return reply?.value;
  };
  const names = async () => (await call('sidebar', { op: 'state', sheet: 0 })).sidebar.labels.map((label: any) => label.name);

  // 'undefined': there is no `process` where the template ran. A sheet without a title goes by its layout's label.
  assert.deepEqual(await names(), ['May undefined', 'First undefined']);
  await call('requestBookStatus', (await call('currentProject')).id);
  assert.equal(statuses.at(-1).state, 'ready', statuses.at(-1).message);
  assert.equal(statuses.at(-1).template.spreads.one.label, 'First undefined');

  // A changed template is read again.
  await writeFile(join(backend.bookFolder, 'template/index.tsx'), template(hostile(marker, outside.port, outside.udp), 'Second'));
  await call('reload');
  assert.deepEqual(await names(), ['May undefined', 'Second undefined']);

  // The frames the Book check and export render in run the same template, against the service's own server.
  // Built from the repository root, where the unit tests run.
  const { startEditor } = await import(pathToFileURL(resolve('mac/service/editor-server.mjs')).href);
  editor = await startEditor(backend);
  const checked = new Promise<any>((done) => backend!.setJobListener((event) => { if (event.kind === 'checkDone') done(event.report); }));
  await call('check', { op: 'run' });
  const report = JSON.stringify(await checked);
  assert.doesNotMatch(report, /if_session|authoring-check-failed/);

  await new Promise((done) => setTimeout(done, 2000));
  assert.deepEqual(outside.reached, []);
  assert.equal((globalThis as { imageflowTemplateRan?: true }).imageflowTemplateRan, undefined);
  assert.equal(await exists(marker), false);
});

test('a template that fails to load is reported, and the book is shown as saved', nightly, async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-isolation-'));
  let backend: Awaited<ReturnType<typeof createNodeBackend>> | undefined;
  t.after(async () => { await backend?.close(); await rm(work, { recursive: true, force: true }); });
  const folder = await book(work, template("throw new Error('broken on purpose');", 'Broken'));
  backend = await createNodeBackend({ userData: join(work, 'user-data'), book: folder, edit: '' });
  const statuses: any[] = [];
  await backend.subscribe((channel, payload: any) => { if (channel === 'bookStatus' && payload.type === 'status') statuses.push(payload.status); });
  const { value } = await backend.call('currentProject', []) as { value: any };
  assert.equal(value.project.cover, undefined);
  assert.deepEqual(value.sheets, ['named', 'unnamed']);
  await backend.call('requestBookStatus', [value.id]);
  assert.deepEqual(statuses.at(-1), { state: 'error', message: 'broken on purpose' });
});

test('closing while a template still loads does not wait for it', nightly, async (t) => {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-isolation-'));
  let backend: Awaited<ReturnType<typeof createNodeBackend>> | undefined;
  t.after(async () => { await backend?.close(); await rm(work, { recursive: true, force: true }); });
  const folder = await book(work, template('', 'Fine'));
  backend = await createNodeBackend({ userData: join(work, 'user-data'), edit: folder });
  await backend.call('currentProject', []);
  // The reload starts a frame for the changed template, which keeps it busy: the reader would wait 30 s for it.
  await writeFile(join(folder, 'template/index.tsx'), template('for (;;) {}', 'Endless'));
  const asked = backend.call('reload', []).catch(() => {});
  await new Promise((resolve) => setTimeout(resolve, 3000));
  const started = Date.now();
  await backend.close();
  assert.ok(Date.now() - started < 10_000, 'close took ' + (Date.now() - started) + ' ms');
  await asked;
});
