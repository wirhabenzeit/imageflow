import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { test } from 'node:test';

// The native app's document service starts an editor server per book, every one of them on 127.0.0.1. A browser
// scopes cookies by host, not by port, so it keeps one jar for all of them.

test('two books on one host keep their sessions apart', async (t) => {
  const dist = await mkdtemp(join(tmpdir(), 'imageflow-editor-session-'));
  const servers: { close(): Promise<void> }[] = [];
  t.after(async () => {
    for (const server of servers) await server.close();
    await rm(dist, { recursive: true, force: true });
  });
  await mkdir(join(dist, 'assets'));
  await writeFile(join(dist, 'assets/app.js'), 'export {};');
  await writeFile(join(dist, 'index.html'), '<!doctype html><title>frame</title>');
  const { startEditor } = await import(pathToFileURL(resolve('mac/service/editor-server.mjs')).href);

  const jar = new Map<string, string>();
  const books = [];
  for (let index = 0; index < 2; index++) {
    let told: { cookieName?: string } = {};
    const editor = await startEditor({ dist: async () => dist, call: async () => null, fetchRender: async (target: string) => target.endsWith('.js')
        ? { status: 200, headers: { 'content-type': 'text/javascript', 'content-security-policy': "default-src 'none'" }, body: '' } : { status: 404 },
      offlinePolicy: "default-src 'none'; connect-src 'self'",
      setOrigins: (origins: { cookieName?: string }) => { told = origins; } });
    servers.push(editor);
    const page = await fetch(editor.url);
    const [name, value] = page.headers.get('set-cookie')!.split(';')[0].split('=');
    // A session cookie: it lasts as long as the book is open, not an hour.
    assert.doesNotMatch(page.headers.get('set-cookie')!, /max-age|expires/i);
    // The host and the service's own Chromium are told the name the server set.
    assert.equal(name, editor.cookieName);
    assert.equal(told.cookieName, editor.cookieName);
    assert.equal(value, editor.secret);
    // Nothing of the secret is in the name, which is not a secret itself.
    assert.match(name, /^if_session_[0-9a-f]{16}$/);
    assert.ok(!editor.secret.includes(name.slice('if_session_'.length)));
    jar.set(name, value);
    books.push({ name, frame: editor.origins.render + '/render/' + randomUUID() });
  }
  assert.equal(jar.size, 2);
  // Scripts on the origin of the frames bring the policy that a worker made of one is held to, and none becomes a service worker.
  const [{ frame, name }] = books, cookie = name + '=' + jar.get(name);
  const script = await fetch(frame + '/template/template.js', { headers: { cookie } });
  assert.equal(script.headers.get('content-security-policy'), "default-src 'none'");
  const asset = await fetch(new URL('/assets/app.js', frame));
  assert.equal(asset.headers.get('content-security-policy'), "default-src 'none'; connect-src 'self'");
  assert.equal((await fetch(frame + '/template/template.js', { headers: { cookie, 'service-worker': 'script' } })).status, 403);

  const status = async (url: string, cookies: [string, string][]) => {
    const response = await fetch(url, { headers: { cookie: cookies.map((entry) => entry.join('=')).join('; ') } });
    await response.arrayBuffer();
    // Every answer of the render server, refusals too, keeps the frames of the template out of the editor page's process.
    assert.equal(response.headers.get('origin-agent-cluster'), '?1');
    return response.status;
  };
  for (const [own, other] of [[books[0], books[1]], [books[1], books[0]]]) {
    assert.equal(await status(own.frame, [...jar]), 200);
    assert.equal(await status(own.frame, [[own.name, jar.get(own.name)!]]), 200);
    assert.equal(await status(own.frame, [[other.name, jar.get(other.name)!]]), 403);
    // The other book's secret under this book's name is refused as well.
    assert.equal(await status(own.frame, [[own.name, jar.get(other.name)!]]), 403);
    // A second cookie of this book's name, as a page could set with a longer path (sent first), does not
    // replace the book's own.
    assert.equal(await status(own.frame, [[own.name, 'forged'], [own.name, jar.get(own.name)!]]), 200);
  }
});
