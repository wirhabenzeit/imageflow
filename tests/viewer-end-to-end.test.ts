import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { extname, join } from 'node:path';
import test from 'node:test';
import { build as esbuild } from 'esbuild';
import { chromium } from 'playwright-core';
import { build } from 'vite';
import { projectSchema } from '../src/project';
import { readHeader, readState } from '../viewer/sync-format';
import { bundleTemplate } from '../viewer/template-build';
import { bundleRecord, templateHash } from '../viewer/template-bundle';
import worker from '../viewer/worker';

/*
 * The web viewer from end to end, in Chrome: the viewer as `npm run viewer:build` makes it, served on its two origins
 * by the Worker's own code (viewer/worker.ts, with its Content Security Policies), reads two books from a fake iCloud
 * and shows them. It asks that "Opening…" goes away and that a sheet is drawn in a frame of the render origin: for two
 * days no book opened (#798, the frames got no message), and every other test passed.
 *
 * Nothing leaves this computer. Apple's CloudKit JS is replaced by `fakeCloudKit`, a book's larger records are
 * downloaded from an address of iCloud that the test answers, and any other request fails the test.
 */

const root = process.cwd();
const sample = join(root, 'sample/starter');
const dist = join(root, '.build/viewer-end-to-end');
const sha256 = (bytes: Uint8Array | string) => createHash('sha256').update(bytes).digest('hex');
const cloudKitJS = 'https://cdn.apple-cloudkit.com/ck/2/cloudkit.js';
const downloads = 'https://cvws.icloud-content.com/';
// From a click on a book to its first sheet, a template may be compiled in the page: a few seconds, more on a busy runner.
const patience = 60_000;

// ---- The fake iCloud: zones of records, as the apps sync a book (src/sync-snapshot.ts, viewer/books.ts)

type Zone = Map<string, Buffer>;
const mirrored = 'Read from the mirror of a linked text.';

/**
 * The starter book as a zone of records: content blobs of its template, texts and files, the state blob, and one
 * commit header. `linked` makes it a book of format 8 in version 3 of the sync format, as the native app writes one,
 * with a linked text that is read from its mirror and the template that a Mac compiled; otherwise it is a book as ImageFlow 1.1 syncs it, in version 2.
 */
function bookZone(bookId: string, title: string, linked: boolean): Zone {
  const zone: Zone = new Map();
  const blob = (bytes: Buffer | string) => { const digest = sha256(bytes); zone.set('content/' + digest, Buffer.from(bytes)); return digest; };
  const content: Record<string, string> = {};
  for (const folder of ['template', 'texts', 'files']) {
    for (const entry of readdirSync(join(sample, folder), { recursive: true, withFileTypes: true })) {
      if (!entry.isFile()) continue;
      const file = join(entry.parentPath, entry.name);
      content[file.slice(sample.length + 1).replaceAll('\\', '/')] = blob(readFileSync(file));
    }
  }
  // Read as an app reads project.json, which fills in what the file leaves out, and written as a sync writes it.
  const project: Record<string, any> = { ...projectSchema.parse(JSON.parse(readFileSync(join(sample, 'project.json'), 'utf8'))), bookId, title };
  const mirror: Record<string, unknown> = {};
  if (linked) {
    project.schemaVersion = 8;
    project.texts.arrival = { linked: { name: 'arrival.md' } };
    delete content['texts/arrival.md'];
    mirror['markdown:arrival'] = { digest: blob(`---\ntitle: Arriving\n---\n\n${mirrored}\n`), ext: '.md', observed: '2026-12-30T10:20:30.123Z' };
  }
  // One photo has a preview, which a frame asks the viewer for through the service worker and the bridge: the cover's.
  // The sample has no photo files, so the template's own picture stands in.
  const preview = readFileSync(join(sample, 'template/preview.jpg'));
  const original = sha256('the original of sunset.jpg');
  zone.set(`proxies/${original}-preview-v1.jpg`, preview);
  const state = {
    version: linked ? 2 : 1, project, photos: JSON.parse(readFileSync(join(sample, 'photos.json'), 'utf8')),
    assetsMeta: { version: 1, assets: { sunset: { digest: original, width: 1200, height: 1200, verified: '2026-12-30T10:20:30.123Z' } } },
    content, originals: {}, proxies: { [original]: { sha256: sha256(preview), ext: '.jpg' } }, ...(linked ? { named: {}, mirror } : {}),
  };
  const header = {
    version: linked ? 3 : 2, commitId: bookId.replace(/^.{8}/, 'c0ffee00'), bookId, parents: [], bookStateRevision: sha256('revision of ' + bookId),
    createdAt: '2026-12-30T10:20:30.123Z', title, stateDigest: blob(JSON.stringify(state)), ...(linked ? { bookFormat: 8 } : {}),
  };
  zone.set(`snapshots/${header.commitId}.json`, Buffer.from(JSON.stringify(header)));
  // The viewer's own readers take both as they are; otherwise the test would show a book no app can sync.
  assert.deepEqual(readHeader(header), header);
  assert.ok(readState(state, (text) => assert.fail(text)));
  return zone;
}

/** The sample's template as the app compiles and stores it (`TemplateBundle.encoded`). */
async function compiledTemplate(): Promise<[string, Buffer]> {
  const folder = join(sample, 'template');
  const sources = new Map<string, Uint8Array>(readdirSync(folder, { recursive: true, withFileTypes: true }).filter((entry) => entry.isFile())
    .map((entry) => join(entry.parentPath, entry.name)).map((file) => [file.slice(folder.length + 1).replaceAll('\\', '/'), readFileSync(file)]));
  const hash = (await templateHash(sources))!, { files: made, urls } = await bundleTemplate(esbuild, sources);
  const files = [...made].map(([name, contents]) => ({ name, contents }));
  const about = { templateHash: hash, files: files.map(({ name, contents }) => ({ name, size: contents.length })), urls, pictureScopes: {}, warnings: [] };
  const body = Buffer.concat([Buffer.from(JSON.stringify(about) + '\n'), ...files.map(({ contents }) => contents)]);
  return [bundleRecord(hash), Buffer.concat([Buffer.from(sha256(body) + '\n'), body])];
}

const books = [
  { bookId: '3f1c2a9e-5b7d-4c61-9a0e-2d4b6f8a1c35', title: 'Along the coast', linked: false, text: 'We reached the coast in the last light of the afternoon.' },
  { bookId: '8d2b4c6e-1a3f-4e5d-9b7c-0f1e2d3c4b5a', title: 'Along the coast, native', linked: true, text: mirrored },
];
const zones = new Map(books.map(({ bookId, title, linked }) => [bookId, bookZone(bookId, title, linked)]));
for (const { bookId, linked } of books) if (linked) zones.get(bookId)!.set(...await compiledTemplate());

type FakeRecord = { size: number; sha256: string; data?: string };
/**
 * The part of CloudKit JS that viewer/main.ts uses, for a signed-in user. It runs in the page, in place of Apple's
 * script. Small records carry their bytes; the others name a download address, as iCloud does for an asset.
 */
function fakeCloudKit(store: Record<string, Record<string, FakeRecord>>, downloads: string) {
  const record = (zone: string, recordName: string, keys: string[]) => {
    const { size, sha256, data } = store[zone][recordName];
    const fields: Record<string, { value: unknown }> = { size: { value: size }, sha256: { value: sha256 },
      ...(data ? { data: { value: data } } : { asset: { value: { downloadURL: downloads + zone + '/' + recordName + '?name=${f}' } } }) };
    return { recordName, fields: Object.fromEntries(Object.entries(fields).filter(([key]) => keys.includes(key))) };
  };
  const privateCloudDatabase = {
    fetchAllRecordZones: async () => ({ zones: ['_defaultZone', ...Object.keys(store)].map((zoneName) => ({ zoneID: { zoneName } })) }),
    // Everything without a token, and nothing new since.
    fetchRecordZoneChanges: async ({ zoneID, syncToken, desiredKeys }: { zoneID: { zoneName: string }; syncToken?: string; desiredKeys: string[] }) => ({ zones: [{
      records: syncToken ? [] : Object.keys(store[zoneID.zoneName]).map((name) => record(zoneID.zoneName, name, desiredKeys)), syncToken: 'all', moreComing: false,
    }] }),
    fetchRecords: async (names: { recordName: string }[], { zoneID, desiredKeys }: { zoneID: { zoneName: string }; desiredKeys: string[] }) => {
      const known = names.filter(({ recordName }) => Object.hasOwn(store[zoneID.zoneName] ?? {}, recordName));
      return {
        records: known.map(({ recordName }) => record(zoneID.zoneName, recordName, desiredKeys)),
        errors: names.filter((name) => !known.includes(name)).map(() => ({ ckErrorCode: 'NOT_FOUND' })),
      };
    },
  };
  const never = () => new Promise(() => {});
  Object.assign(window, { CloudKit: {
    configure() {},
    getDefaultContainer: () => ({ privateCloudDatabase, setUpAuth: async () => ({ userRecordName: '_user' }), whenUserSignsIn: never, whenUserSignsOut: never }),
  } });
  window.dispatchEvent(new Event('cloudkitloaded'));
}
const store = Object.fromEntries([...zones].map(([bookId, zone]) => [bookId, Object.fromEntries([...zone].map(([name, bytes]): [string, FakeRecord] =>
  [name, { size: bytes.length, sha256: sha256(bytes), ...(bytes.length < 16_384 ? { data: bytes.toString('base64') } : {}) }]))]));

// ---- The viewer, built and served

const types: Record<string, string> = {
  '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png',
  '.wasm': 'application/wasm', '.webmanifest': 'application/manifest+json', '.woff2': 'font/woff2',
};
/** A local server that answers as the Worker does on Cloudflare: the built files, by the host that is asked. */
async function serve() {
  const ASSETS = { fetch: async (request: Request) => {
    const file = join(dist, new URL(request.url).pathname);
    return existsSync(file) ? new Response(readFileSync(file), { headers: { 'Content-Type': types[extname(file)] ?? 'application/octet-stream' } })
      : new Response('Not found', { status: 404 });
  } };
  const origins = { viewer: '', render: '' };
  const server = createServer(async (request, response) => {
    const answer = await worker.fetch(new Request(`http://${request.headers.host}${request.url}`, { method: request.method, headers: request.headers as Record<string, string> }),
      { ASSETS, VIEWER_ORIGIN: origins.viewer, RENDER_ORIGIN: origins.render });
    response.writeHead(answer.status, Object.fromEntries(answer.headers)).end(Buffer.from(await answer.arrayBuffer()));
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  // One server under two names, as `npm run viewer:dev` has it (viewer/origins.ts), on a port nothing else uses.
  const { port } = server.address() as AddressInfo;
  return Object.assign(origins, { viewer: `http://localhost:${port}`, render: `http://127.0.0.1:${port}`, server });
}

/** An installed Chrome. Without one the test is skipped on a developer's computer, and fails where `CI` is set. */
async function chrome() {
  // Only `localhost` and 127.0.0.1 resolve, so that a request the test does not answer cannot reach anything.
  try { return await chromium.launch({ channel: 'chrome', args: ['--host-resolver-rules=MAP localhost 127.0.0.1, MAP * ~NOTFOUND, EXCLUDE 127.0.0.1'] }); }
  catch (error) {
    if (process.env.CI || !/is not found|executable doesn't exist/i.test(String(error))) throw error;
    return undefined;
  }
}

test('the web viewer lists the books of an iCloud account and shows each one', { timeout: 300_000 }, async (t) => {
  const browser = await chrome();
  if (!browser) { t.skip('Google Chrome is not installed: the viewer was not opened in a browser.'); return; }
  const { server, viewer, render } = await serve();
  try {
    // A build of another mode than production, for local origins; the token only has to be there.
    Object.assign(process.env, { VITE_VIEWER_ORIGIN: viewer, VITE_RENDER_ORIGIN: render, VITE_CLOUDKIT_API_TOKEN: 'none' });
    await build({ configFile: join(root, 'viewer/vite.config.ts'), mode: 'development', logLevel: 'error', build: { outDir: dist, emptyOutDir: true } });

    const context = await browser.newContext({ viewport: { width: 1280, height: 800 } });
    const unexpected: string[] = [], errors: string[] = [], previews: string[] = [];
    await context.route(/^https?:/, async (route) => {
      const url = route.request().url();
      if (url.startsWith(viewer + '/') || url.startsWith(render + '/')) return route.continue();
      if (url === cloudKitJS) return route.fulfill({ contentType: 'text/javascript', body: `(${fakeCloudKit})(${JSON.stringify(store)}, ${JSON.stringify(downloads)})` });
      const [zone, ...name] = url.startsWith(downloads) ? decodeURIComponent(new URL(url).pathname).slice(1).split('/') : [];
      const bytes = zones.get(zone)?.get(name.join('/'));
      if (!bytes || !url.endsWith('?name=blob')) { unexpected.push(url); return route.abort(); }
      if (name[0] === 'proxies') previews.push(zone);
      return route.fulfill({ body: bytes, headers: { 'Access-Control-Allow-Origin': '*' } });
    });
    for (const book of books) {
      await t.test(`${book.title} (version ${book.linked ? 3 : 2} of the sync format)`, async () => {
        const page = await context.newPage();
        page.on('pageerror', (error) => errors.push(String(error)));
        // Whether a frame of the render origin shows the text. A frame also holds every sheet unseen, to measure it:
        // that copy does not count.
        const drawn = async (text: string) => {
          for (const frame of page.frames()) {
            if (frame.url().startsWith(render + '/render/') && await frame.getByText(text).filter({ visible: true }).count().catch(() => 0)) return true;
          }
          return false;
        };
        const until = async (what: string, met: () => Promise<boolean>) => {
          for (const end = Date.now() + patience; !await met(); await new Promise((resolve) => setTimeout(resolve, 100))) {
            // An error that nothing caught is the reason more often than not: it ends the wait at once.
            if (errors.length) assert.fail(`${what}. A page threw: ${errors[0]}`);
            if (Date.now() > end) assert.fail(`${what}, after ${patience / 1000} s. The page says: ${(await page.locator('body').innerText()).replace(/\s+/g, ' ').slice(0, 300)}`);
          }
        };
        // Types a page number, as a reader does, until a frame shows what is on that page: a key pressed too early is lost.
        const turnTo = (number: number, text: string) => until(`No frame of the render origin has drawn page ${number}`, async () => {
          if (await drawn(text)) return true;
          await page.keyboard.type(String(number));
          await page.keyboard.press('Enter');
          return false;
        });
        try {
          await page.goto(viewer + '/?debug');
          const titles = page.locator('.vw-book-card:not(.loading) .vw-book-title');
          await until('The library does not list the books', async () => await titles.count() === books.length);
          assert.deepEqual((await titles.allTextContents()).sort(), books.map(({ title }) => title).sort());

          await page.locator('.vw-book-card').filter({ has: page.getByText(book.title, { exact: true }) }).click();
          const opening = page.locator('.present-wait');
          // Read in one step: between a count and a text of its own the book may open, and the text of what is gone is waited for in vain.
          await until(`“${book.title}” is still opening`, async () => { const said = await opening.allInnerTexts(); return !said.length || said.some((text) => /could not be opened/.test(text)); });
          assert.equal(await opening.count(), 0, 'The book could not be opened: ' + await opening.allInnerTexts());
          // What a Mac compiled is used, and a template is compiled here only without it.
          assert.match(await page.locator('#log').innerText(), book.linked ? /template: \d+ files came compiled/ : /template: \d+ files compiled in/);
          // The book opens at its cover, which the sample leaves empty. Page 1 is the sheet `title`, with a heading from
          // project.json and a photo, whose preview the frame gets from iCloud through the service worker and the viewer.
          await turnTo(1, 'A week on Senja in March');
          await until('The sheet has not asked for its photo', async () => previews.includes(book.bookId));
          // Page 7 is a text page: of a content blob, or of the mirror for the linked text.
          await turnTo(7, book.text);
        } finally { await page.close(); }
      });
    }
    assert.deepEqual(unexpected, [], 'The viewer asked for something outside the test.');
    assert.deepEqual(errors, [], 'A page threw an error that nothing caught.');
  } finally {
    await browser.close();
    server.closeAllConnections();
    await new Promise((resolve) => server.close(resolve));
  }
});
