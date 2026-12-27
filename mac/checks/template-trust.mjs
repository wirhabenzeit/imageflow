// Whether to trust the template of a book (ADR 0006): the app asks once, keeps the answer and holds the pages of the template to it. The template of the check asks two sites for something wherever it is drawn, a server of the check's own on this Mac that counts who gets
// through. The app is told to take the security policies off its pages, and to serve them a script for workers (`IMAGEFLOW_TEST_PROBE`): what is refused is refused by its filter. Besides `fetch` the template tries every other way out,
// of which the app's request filter hears only some. Names that are looked up are read from Chromium's own log.
// Nor does Chromium ask for anything itself (Outside.inc): its log names every request, also of those that would get nowhere here.
// Nothing here reaches the internet: no other name is resolved.
// Usage: npm run build && bash mac/build.sh && node mac/checks/template-trust.mjs
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, readFile, readdir, realpath, rm, writeFile } from 'node:fs/promises';
import { createSocket } from 'node:dgram';
import { createServer } from 'node:https';
import { createServer as createPlainServer } from 'node:net';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

async function until(what, read, test = Boolean, seconds = 40) {
  let value;
  for (const end = Date.now() + seconds * 1000; Date.now() < end; await sleep(50)) if (test(value = await read())) return value;
  throw new Error('Not within ' + seconds + ' s: ' + what + ' ' + JSON.stringify(value)?.slice(0, 1500));
}

const dir = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-template-trust-')));
const note = message => console.log('ok   ' + message);

async function checkTrust() {
  const root = join(dir, 'documents'), userData = join(root, 'data'), hits = [], greeted = new Set();
  await mkdir(root, { recursive: true });
  const [key, cert] = ['key.pem', 'cert.pem'].map(name => join(root, name));
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=localhost', '-keyout', key, '-out', cert], { stdio: 'ignore' });
  /** `at`: when the page asked, as it says itself, or else when the server heard of it. */
  const hit = (request, by = '') => {
    const query = new URL(request.url, 'https://x').searchParams;
    hits.push({ site: request.headers.host.split('.')[0], where: query.get('where') + by, at: Number(query.get('at')) || Date.now() });
  };
  const server = createServer({ key: await readFile(key), cert: await readFile(cert), SNICallback: (name, done) => { greeted.add(name); done(null); } }, (request, response) => {
    hit(request);
    response.writeHead(200, { 'access-control-allow-origin': '*', 'cache-control': 'no-store' });
    response.end('here');
  });
  server.on('upgrade', (request, socket) => { hit(request, ' socket'); socket.destroy(); });
  await new Promise(done => server.listen(0, '127.0.0.1', done));
  // What WebRTC would talk to, and WebTransport, which uses the port of the sites.
  const strays = [], relay = createSocket('udp4'), quic = createSocket('udp4'), relayStream = createPlainServer(socket => { strays.push('relay by TCP'); socket.destroy(); });
  relay.on('message', () => strays.push('WebRTC'));
  quic.on('message', () => strays.push('WebTransport'));
  await new Promise(done => relay.bind(0, '127.0.0.1', done));
  await new Promise(done => quic.bind(server.address().port, '127.0.0.1', done));
  await new Promise(done => relayStream.listen(0, '127.0.0.1', done));
  const { port } = server.address(), site = 'https://site.localhost:' + port, other = 'https://other.localhost:' + port;
  const inWorker = `const kind = new URL(location.href).searchParams.get('kind');
for (const site of ['${site}', '${other}']) {
  fetch(site + '/?where=' + kind).catch(() => {});
  try { new WebSocket(site.replace('https', 'wss') + '/?where=' + kind); } catch {}
  try { new WebTransport(site + '/?where=' + kind).ready.catch(() => {}); } catch {}
}
`;
  const probeScript = join(root, 'probe.js');
  await writeFile(probeScript, inWorker);

  const probe = `
{
  const page = globalThis as any;
  if (page.document && page.location.pathname.startsWith('/render/')) setTimeout(() => {
    const again = 0;
    const where = page.top === page ? 'hidden' : 'editor', attempt = (work: () => unknown) => { try { Promise.resolve(work()).catch(() => {}); } catch {} };
    for (const site of ['${site}', '${other}']) attempt(() => page.fetch(site + '/?where=' + where + '&at=' + Date.now()));
    if (again && where === 'hidden') setInterval(() => { for (const site of ['${site}', '${other}']) attempt(() => page.fetch(site + '/?where=hidden&at=' + Date.now())); }, again);
    if (where === 'editor') {
      const script = (kind: string) => page.location.pathname.replace(/\\/$/, '') + '/template/probe.js?kind=' + kind;
      attempt(() => page.navigator.serviceWorker.register(script('service')));
      attempt(() => new page.SharedWorker(script('shared')));
      attempt(() => new page.Worker(script('module'), { type: 'module' }));
      attempt(() => new page.WebSocket('${other}'.replace('https', 'wss') + '/?where=editor'));
      attempt(() => new page.WebTransport('${other}/?where=editor'));
      for (const [rel, name] of [['preconnect', 'connected'], ['dns-prefetch', 'looked-up']])
        page.document.head.append(Object.assign(page.document.createElement('link'), { rel, href: 'https://' + name + '.localhost:${port}' }));
      attempt(async () => {
        const peer = page.__peer = new page.RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:${relay.address().port}' },
          { urls: ['stun:broadcasthost:9999', 'turn:broadcasthost:9999?transport=tcp'], username: 'a', credential: 'b' },
          { urls: 'turn:127.0.0.1:${relayStream.address().port}?transport=tcp', username: 'a', credential: 'b' }] });
        peer.createDataChannel('out');
        await peer.setLocalDescription(await peer.createOffer());
      });
    }
  }, 0);
}
`;
  async function bookOf(name, isPlain = false) {
    const folder = join(root, name + '.imageflow');
    await cp('sample/starter', folder, { recursive: true, mode: constants.COPYFILE_FICLONE, filter: path => basename(path) !== 'node_modules' });
    await cp('sample/shared/photos', join(folder, 'photos'), { recursive: true });
    if (!isPlain) await change(folder, code => code.replace('network: [mapOrigin, elevationOrigin]', `network: ['${site}']`) + probe);
    return folder;
  }
  async function change(folder, by) {
    const index = join(folder, 'template/index.tsx'), before = await readFile(index, 'utf8'), after = by(before);
    assert.notEqual(after, before);
    await writeFile(index, after);
  }
  const record = async name => {
    for (const id of await readdir(join(userData, 'books'))) {
      const state = join(userData, 'books', id), home = await readFile(join(state, 'home.json'), 'utf8').catch(() => '');
      if (home.includes(name + '.imageflow')) return JSON.parse(await readFile(join(state, 'approvals.json'), 'utf8').catch(() => '{}'));
    }
    throw new Error('No state of ' + name);
  };

  const children = [];
  // Chromium keeps pages from servers on this Mac, as the sites of this check are.
  async function launch(name, data, ...books) {
    const work = join(root, 'work ' + name), log = [], waiting = new Map();
    await mkdir(work);
    const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--work', work, '--user-data', data,
      '--use-mock-keychain', '--log-net-log=' + join(root, 'net ' + name + '.json'), '--ignore-certificate-errors', '--disable-features=LocalNetworkAccessChecks', '--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE *.localhost , EXCLUDE broadcasthost , EXCLUDE 127.0.0.1',
      ...books.flatMap(book => ['--book', book]), '-ApplePersistenceIgnoreState', 'YES'],
    { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(root, 'cache'), IMAGEFLOW_TEST_PROBE: probeScript }, stdio: ['pipe', 'ignore', 'pipe'] });
    children.push(child);
    child.stdin.on('error', () => {});
    let next = 0;
    createInterface({ input: child.stderr }).on('line', line => {
      if (!line.startsWith('TEST ')) return log.push(line);
      const reply = JSON.parse(line.slice(5));
      waiting.get(reply.id)?.(reply);
    });
    const exited = new Promise(done => child.once('exit', done));
    const request = command => new Promise((done, fail) => {
      const id = ++next, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command) + '\n' + log.slice(-30).join('\n'))), 40_000);
      waiting.set(id, reply => { clearTimeout(timer); waiting.delete(id); if (reply.error) fail(new Error(reply.error)); else done(reply); });
      child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
    });
    const inWindow = (book, command) => request({ cmd: 'window', book, command });
    return { request, inWindow,
      trust: book => inWindow(book, { cmd: 'trust', op: 'state' }),
      /** Chooses, and waits until the sheet has gone: a window under one neither closes nor lets the app quit. */
      async answer(book, trust) {
        await inWindow(book, { cmd: 'trust', op: 'answer', trust });
        await until('the sheet goes', () => inWindow(book, { cmd: 'trust', op: 'state' }), state => !state.asking && !state.sheet);
      },
      /** Closes the window, and waits until it has. */
      async close(book) {
        await request({ cmd: 'close', book });
        await until(book + ' is closed', async () => (await request({ cmd: 'state' })).documents.map(one => one.book), books => !books.includes(book));
      },
      /** How often the previews of a book were drawn, all of them. */
      passes: () => log.filter(line => line.startsWith('Preview pass finished: 18 sheets, 0 failures')).length,
      sites: async book => (await request({ cmd: 'editing', book })).sites,
      question: (book, sites) => until('the question', () => request({ cmd: 'window', book, command: { cmd: 'trust', op: 'state' } }).catch(() => ({})), state => state.asking && state.sheet && state.origins.join() === sites.join()),
      shown: book => until('the page of ' + book, async () => (await request({ cmd: 'state' })).documents.find(one => one.book === book)?.page && await inWindow(book, { cmd: 'sidebar', op: 'state' }),
        state => state && state.ready && state.rendered && state.aligned, 90),
      refused: async book => (await inWindow(book, { cmd: 'refusals' })).refusals.filter(one => one.kind === 'request').map(one => new URL(one.url).origin),
      /** Waits until the template has tried every way out: what its workers ask for is refused by name. A service worker never comes to be, since the app answers only what a page asks for. */
      async tried(book) {
        const { refusals } = await until('the workers have asked', () => inWindow(book, { cmd: 'refusals' }),
          state => ['shared', 'module'].every(kind => state.refusals.some(one => one.url === other + '/?where=' + kind)));
        await sleep(4000);
        assert.ok(!refusals.some(one => one.url.endsWith('=service')));
      },
      async quit() {
        await request({ cmd: 'quit' }).catch(() => {});
        assert.equal(await Promise.race([exited, sleep(20_000, 'still running', { ref: false })]), 0, log.slice(-30).join('\n'));
      } };
  }
  /** The names that Chromium looked up in a launch that has quit. */
  async function lookups(name) {
    const { constants, events } = JSON.parse(await readFile(join(root, 'net ' + name + '.json'), 'utf8')), names = new Set();
    const types = Object.entries(constants.logEventTypes).filter(([type]) => type.startsWith('HOST_RESOLVER')).map(([, id]) => id);
    for (const { type, params } of events) if (params?.host && types.includes(type)) names.add(params.host.replace(/^https?:\/\//, '').replace(/:\d+$/, ''));
    return names;
  }
  /** The hosts that anything in a launch that has quit asked for or looked up, or connected to, but the app's own and `sites`. */
  async function strangers(name, sites) {
    const { constants, events } = JSON.parse(await readFile(join(root, 'net ' + name + '.json'), 'utf8')), found = new Set(await lookups(name));
    const id = constants.logEventTypes, known = new Set(['editor', 'render', 'about', '127.0.0.1', 'localhost', ...sites.map(site => new URL(site).hostname)]);
    let own = 0;
    for (const { type, params } of events) {
      // An address of Google's stands here for "the internet": Chromium asks the system for a route to it, over UDP, and sends nothing.
      if (type === id.TCP_CONNECT_ATTEMPT && params?.address) found.add(params.address.replace(/:\d+$/, ''));
      if (type !== id.URL_REQUEST_START_JOB || !/^(https?|wss?):/.test(params?.url)) continue;
      const host = new URL(params.url).hostname;
      if (known.has(host)) own += 1; else found.add(host);
    }
    assert.ok(own, 'the log has the requests');
    // This Mac's own servers are looked at one by one (`hits`). And every name outside becomes "~notfound" here before it is looked up, those of `sites` too: such a lookup is known by its request alone.
    return [...found].filter(host => !known.has(host) && host !== '~notfound' && host !== '[::1]' && !host.endsWith('.localhost'));
  }
  const got = (from, name, where) => hits.slice(from).some(one => one.site === name && one.where === where);
  /** The editor and a hidden page both get through to the site from here on. */
  const reached = from => until('the site is reached', () => [got(from, 'site', 'editor'), got(from, 'site', 'hidden')], both => both.every(Boolean), 60);

  try {
    // Two books that nobody trusts, and one with a template of ImageFlow's own.
    const [asked, declined, own] = [await bookOf('Asked'), await bookOf('Declined'), await bookOf('Own', true)];
    const first = await launch('first', userData, asked);
    const question = await first.question('Asked', [site]);
    assert.deepEqual([question.message, question.buttons], ['Trust this book’s template?', ['Trust This Book', 'Not Now']]);
    assert.equal(question.detail, 'Its template contains code that loads maps or data from:\n' + site +
      '\n\nTrust only books you made or got from someone you trust. A trusted book does not ask again, even when its template changes.');
    if (process.env.IMAGEFLOW_TRUST_PICTURE) await first.request({ cmd: 'sheet', book: 'Asked', path: resolve(process.env.IMAGEFLOW_TRUST_PICTURE) });
    await first.shown('Asked');
    assert.deepEqual(await first.sites('Asked'), []);
    await until('the filter refuses both sites', () => first.refused('Asked'), refused => refused.includes(site) && refused.includes(other));
    await first.tried('Asked');
    assert.deepEqual([hits, strays, [...greeted]], [[], [], []], 'nothing reached a site');
    note('Swift: the book opens and is drawn under the question; the editor refuses its sites also to shared and module workers, to sockets, WebTransport, WebRTC and preconnects, and lets no service worker be');

    // Trusted. Nothing else changes, so the pages have to be drawn again for the answer alone.
    await until('the previews', () => first.passes(), passes => passes === 1, 60);
    await first.answer('Asked', true);
    await until('the sites', () => first.sites('Asked'), sites => sites.join() === site);
    const kept = await until('the record', () => record('Asked'), value => value['trust:book']);
    assert.deepEqual([kept['trust:book'], kept['network:' + site].path], [{ path: 'trusted' }, site]);
    assert.match(kept['network:' + site].hash, /^[0-9a-f]{64}$/);
    await sleep(1000);
    assert.equal((await first.trust('Asked')).asking, false, 'what was looked at before the answer does not ask again');
    await reached(0);
    await until('the previews drawn with the site', () => first.passes(), passes => passes === 2);
    await until('a worker reaches the site', () => got(0, 'site', 'module'));
    await sleep(4000);
    // No socket: a policy that names an `https:` site allows none there, and neither does the proxy.
    assert.deepEqual([[...new Set(hits.map(one => one.site + ' ' + one.where))].sort(), strays, [...greeted]], [['site editor', 'site hidden', 'site module'], [], ['site.localhost']], 'only the declared site, and only by a page and its workers');
    note('Swift: Trust This Book was kept; then the editor and all previews were drawn again with the site, and reached no other');

    // Closed and opened again in the same app.
    await first.close('Asked');
    let from = hits.length;
    await first.request({ cmd: 'open', paths: [asked] });
    await first.shown('Asked');
    await until('the editor reaches the site', () => got(from, 'site', 'editor'));
    assert.equal((await first.trust('Asked')).asking, false);

    // One of ImageFlow's own, and one that was declined and is opened again.
    await first.request({ cmd: 'open', paths: [own, declined] });
    const maps = await until('the sites of an own template', () => first.sites('Own'), sites => sites.length === 2);
    assert.equal((await first.trust('Own')).asking, false);
    await first.question('Declined', [site]);
    await first.answer('Declined', false);
    await sleep(500);
    assert.equal((await first.trust('Declined')).asking, false);
    assert.deepEqual(await record('Declined'), {}, 'Not Now is not kept');
    await change(declined, code => code + '\n// Changed.\n');
    await first.question('Declined', [site]);
    await first.answer('Declined', false);
    await first.close('Declined');
    await first.request({ cmd: 'open', paths: [declined] });
    await first.question('Declined', [site]);
    await first.answer('Declined', false);
    // The own one is changed while it is open: its book is one like any other then.
    await change(own, code => code + '\n// Changed.\n');
    await until('the question', () => first.trust('Own'), state => state.asking && state.origins.length === 2);
    assert.deepEqual([await first.sites('Own'), await record('Own')], [[], {}], 'nobody trusted it');
    await first.answer('Own', false);
    await first.quit();
    const looked = await lookups('first');
    assert.ok(looked.has('site.localhost'), [...looked].join());
    assert.deepEqual([...looked].filter(name => /^(other|connected|looked-up)\.|^broadcasthost/.test(name)), [], 'names that were looked up');
    assert.deepEqual(await strangers('first', [site, ...maps]), [], 'hosts that no book asked for');
    note('Swift: Chromium asked for nothing itself');
    note('Swift: opened again, the trusted book asked nothing; the declined one did, and also after a change of its template; a template of ImageFlow’s own asks nothing until it is changed');

    // Another launch, and a template that wants more.
    from = hits.length;
    const second = await launch('second', userData, asked);
    await second.shown('Asked');
    await until('the editor reaches the site', () => got(from, 'site', 'editor'));
    assert.equal((await second.trust('Asked')).asking, false);
    assert.equal(hits.some(one => one.site === 'other'), false);
    // While nobody knows what it declares it reaches nothing.
    const version = /\n  version: '[^']*',/.exec(await readFile(join(asked, 'template/index.tsx'), 'utf8'))[0];
    await change(asked, code => code.replace(version, "\n  version: '',"));
    await until('no sites', () => second.sites('Asked'), sites => !sites.length);
    await change(asked, code => code.replace("\n  version: '',", version));
    await until('the sites again', () => second.sites('Asked'), sites => sites.join() === site);
    // Its hidden pages ask again and again from now on, for as long as they run.
    await change(asked, code => code.replace(`network: ['${site}']`, `network: ['${site}', '${other}']`).replace('const again = 0;', 'const again = 20;'));
    await until('the word about the new site', async () => (await second.request({ cmd: 'editing', book: 'Asked' })).status, status => status.includes('now also loads maps or data from ' + other));
    await until('the new site is reached', () => [got(from, 'other', 'editor'), got(from, 'other', 'hidden')], both => both.every(Boolean), 60);
    assert.equal((await second.trust('Asked')).asking, false);
    assert.ok((await until('the record', () => record('Asked'), value => value['network:' + other]))['trust:book']);

    // Taken back while a PDF is made. Its hidden page and those of the previews were made with the sites, and Chromium takes a moment to end one: none starts a request once the app
    // says that the book reaches nothing. What was sent before may still arrive.
    from = hits.length;
    const pdf = join(root, 'Asked.pdf'), exporting = () => second.inWindow('Asked', { cmd: 'export', op: 'state' });
    await second.inWindow('Asked', { cmd: 'export', op: 'run', path: pdf });
    await until('the export draws with its sites', () => got(from, 'site', 'hidden'));
    await second.request({ cmd: 'menu', path: ['Book', 'Template', 'Stop Trusting This Book’s Template…'] });
    await until('Stop Trusting', () => second.request({ cmd: 'press', title: 'Stop Trusting' }).then(() => true, () => false));
    while ((await second.sites('Asked')).length) await sleep(1);
    const closed = Date.now();
    const ended = await until('the export ends', exporting, state => !state.exporting);
    assert.equal(ended.outcome, 'cancelled', JSON.stringify(ended));
    await assert.rejects(readFile(pdf), { code: 'ENOENT' });
    assert.deepEqual([await second.sites('Asked'), await record('Asked')], [[], {}]);
    await sleep(3000);
    assert.deepEqual([hits.filter(one => one.at > closed).map(one => ({ ...one, at: one.at - closed })), (await second.trust('Asked')).asking], [[], false], 'nothing is asked of a site any more, and not the user');
    await second.quit();
    note('Swift: after a relaunch nothing was asked; while the template’s declarations could not be read it reached nothing; a site that the trusted template newly declares was named, kept and reached; Stop Trusting ended an export that ran, and no page asked a site for anything after it');
  } finally {
    for (const child of children) if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
    for (const one of [relay, quic, relayStream]) one.close();
    server.close();
    server.closeAllConnections();
  }
}

try { await checkTrust(); }
finally { await rm(dir, { recursive: true, force: true, maxRetries: 5 }); }
