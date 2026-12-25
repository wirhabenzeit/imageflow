// The part of template-trust.mjs about books that the app edits itself (`--swift-document`): the app asks, keeps the answer and holds the pages of the template to it, and the
// document service has no part in that. The template of the check asks two sites for something wherever it is drawn, a server of the check's own on this Mac that counts who gets
// through. The service is started through a script that takes the security policies off its pages: what is refused in the editor is refused by the app's own filter.
// Nothing here reaches the internet: no other name is resolved.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, readFile, readdir, writeFile } from 'node:fs/promises';
import { createServer } from 'node:https';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';

async function until(what, read, test = Boolean, seconds = 40) {
  let value;
  for (const end = Date.now() + seconds * 1000; Date.now() < end; await sleep(50)) if (test(value = await read())) return value;
  throw new Error('Not within ' + seconds + ' s: ' + what + ' ' + JSON.stringify(value)?.slice(0, 1500));
}

/** `trusted`: a book that the user trusted in the Electron app, whose data folder is `electron`. */
export async function checkSwiftTrust({ dir, note, trusted, electron }) {
  const root = join(dir, 'documents'), userData = join(root, 'data'), hits = [];
  await mkdir(root, { recursive: true });
  const [key, cert] = ['key.pem', 'cert.pem'].map(name => join(root, name));
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=localhost', '-keyout', key, '-out', cert], { stdio: 'ignore' });
  const server = createServer({ key: await readFile(key), cert: await readFile(cert) }, (request, response) => {
    hits.push({ site: request.headers.host.split('.')[0], where: new URL(request.url, 'https://x').searchParams.get('where') });
    response.writeHead(200, { 'access-control-allow-origin': '*', 'cache-control': 'no-store' });
    response.end('here');
  });
  await new Promise(done => server.listen(0, '127.0.0.1', done));
  const { port } = server.address(), site = 'https://site.localhost:' + port, other = 'https://other.localhost:' + port;
  const service = join(root, 'service.mjs');
  await writeFile(service, `import { ServerResponse } from 'node:http';
const { writeHead } = ServerResponse.prototype;
ServerResponse.prototype.writeHead = function (status, headers) {
  return writeHead.call(this, status, Object.fromEntries(Object.entries(headers ?? {}).filter(([name]) => name.toLowerCase() !== 'content-security-policy')));
};
process.argv[1] = ${JSON.stringify(resolve('mac/service/worker.mjs'))};
await import(${JSON.stringify(pathToFileURL(resolve('mac/service/worker.mjs')).href)});
`);

  const probe = `
{
  const page = globalThis as any;
  if (page.document && page.location.pathname.startsWith('/render/')) setTimeout(() => {
    for (const site of ['${site}', '${other}']) page.fetch(site + '/?where=' + (page.top === page ? 'hidden' : 'editor')).catch(() => {});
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
  async function launch(name, data, ...books) {
    const work = join(root, 'work ' + name), log = [], waiting = new Map();
    await mkdir(work);
    const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--work', work, '--node', process.execPath, '--service', service, '--swift-document', '--user-data', data,
      '--use-mock-keychain', '--disable-background-networking', '--ignore-certificate-errors', '--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE *.localhost , EXCLUDE 127.0.0.1',
      ...books.flatMap(book => ['--book', book]), '-ApplePersistenceIgnoreState', 'YES'],
    { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(root, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: join(root, 'service') }, stdio: ['pipe', 'ignore', 'pipe'] });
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
      sites: async book => (await request({ cmd: 'editing', book })).sites,
      question: (book, sites) => until('the question', () => request({ cmd: 'window', book, command: { cmd: 'trust', op: 'state' } }).catch(() => ({})), state => state.asking && state.sheet && state.origins.join() === sites.join()),
      shown: book => until('the page of ' + book, async () => (await request({ cmd: 'state' })).documents.find(one => one.book === book)?.page && await inWindow(book, { cmd: 'sidebar', op: 'state' }),
        state => state && state.ready && state.rendered && state.aligned, 90),
      refused: async book => (await inWindow(book, { cmd: 'refusals' })).refusals.filter(one => one.kind === 'request').map(one => new URL(one.url).origin),
      /** `body` while the document service does nothing. */
      async alone(book, body) {
        const { pid } = await inWindow(book, { cmd: 'service' });
        process.kill(pid, 'SIGSTOP');
        try { return await body(); } finally { process.kill(pid, 'SIGCONT'); }
      },
      async quit() {
        await request({ cmd: 'quit' }).catch(() => {});
        assert.equal(await Promise.race([exited, sleep(20_000, 'still running', { ref: false })]), 0, log.slice(-30).join('\n'));
      } };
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
    assert.deepEqual(hits, [], 'nothing reached a site');
    note('Swift: the book opens and is drawn under the question; the editor’s filter refuses its sites, and nothing gets out');

    // Asked, declined, asked again for another template and trusted, all without the service.
    await first.alone('Asked', async () => {
      await first.answer('Asked', false);
      await sleep(500);
      assert.equal((await first.trust('Asked')).asking, false);
      assert.deepEqual(await record('Asked'), {}, 'Not Now is not kept');
      await change(asked, code => code + '\n// Changed.\n');
      await first.question('Asked', [site]);
      await first.answer('Asked', true);
      await until('the sites', () => first.sites('Asked'), sites => sites.join() === site);
      const kept = await until('the record', () => record('Asked'), value => value['trust:book']);
      assert.deepEqual([kept['trust:book'], kept['network:' + site].path], [{ path: 'trusted' }, site]);
      assert.match(kept['network:' + site].hash, /^[0-9a-f]{64}$/);
      await sleep(1000);
      assert.equal((await first.trust('Asked')).asking, false, 'what was looked at before the answer does not ask again');
    });
    await reached(0);
    assert.equal(hits.some(one => one.site === 'other'), false, 'a site that is not declared');
    note('Swift: without the document service, Not Now was asked again after a change of the template, and Trust This Book was kept; then editor and previews reached the site, and no other');

    // Closed and opened again in the same app.
    await first.close('Asked');
    let from = hits.length;
    await first.request({ cmd: 'open', paths: [asked] });
    await first.shown('Asked');
    await until('the editor reaches the site', () => got(from, 'site', 'editor'));
    assert.equal((await first.trust('Asked')).asking, false);

    // One of ImageFlow's own, and one that was declined and is opened again.
    await first.request({ cmd: 'open', paths: [own, declined] });
    await until('the sites of an own template', () => first.sites('Own'), sites => sites.length === 2);
    assert.equal((await first.trust('Own')).asking, false);
    await first.question('Declined', [site]);
    await first.answer('Declined', false);
    await first.close('Declined');
    await first.request({ cmd: 'open', paths: [declined] });
    await first.question('Declined', [site]);
    await first.answer('Declined', false);
    await first.quit();
    note('Swift: opened again, the trusted book asked nothing and the declined one did; a template of ImageFlow’s own asks nothing');

    // Another launch, and a template that wants more.
    from = hits.length;
    const second = await launch('second', userData, asked);
    await second.shown('Asked');
    await until('the editor reaches the site', () => got(from, 'site', 'editor'));
    assert.equal((await second.trust('Asked')).asking, false);
    assert.equal(hits.some(one => one.site === 'other'), false);
    await change(asked, code => code.replace(`network: ['${site}']`, `network: ['${site}', '${other}']`));
    await until('the word about the new site', async () => (await second.request({ cmd: 'editing', book: 'Asked' })).status, status => status.includes('now also loads maps or data from ' + other));
    await until('the new site is reached', () => [got(from, 'other', 'editor'), got(from, 'other', 'hidden')], both => both.every(Boolean), 60);
    assert.equal((await second.trust('Asked')).asking, false);
    assert.ok((await until('the record', () => record('Asked'), value => value['network:' + other]))['trust:book']);
    await second.quit();
    note('Swift: after a relaunch nothing was asked; a site that the trusted template newly declares was named, kept and reached');

    if (trusted) {
      const third = await launch('third', electron, trusted);
      await until('the sites', () => third.sites(basename(trusted, '.imageflow')).catch(() => []), sites => sites.length === 2);
      assert.equal((await third.trust(basename(trusted, '.imageflow'))).asking, false);
      await third.quit();
      note('Swift: a book that the user trusted in the Electron app is trusted here');
    }
  } finally {
    for (const child of children) if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
    server.close();
    server.closeAllConnections();
  }
}
