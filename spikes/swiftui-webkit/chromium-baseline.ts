// The same book exported the way the app does it, for comparison: loadProject, the imageflow://render routes of
// desktop/main.ts that an export frame uses, photoFile's renditions (sharp) and desktop/export.ts's printBook (Chromium
// printToPDF, page boxes, preflight). Runs in Electron's main process.
//
//   node spikes/swiftui-webkit/run.mjs chromium <dump folder> <out.pdf> [--cover]   (the book named by <dump>/book.json)
import { app, net, protocol } from 'electron';
import { mkdtemp, readFile, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { extname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { assetTypes, loadProject, renderData } from '../../desktop/project';
import { bundledFontNames } from '../../desktop/fonts';
import { photoFile } from '../../desktop/photos';
import { printBook } from '../../desktop/export';
import { parseOrientation } from '../../src/spread';

// Before anything awaits: Electron takes privileged schemes only before it is ready.
protocol.registerSchemesAsPrivileged([{ scheme: 'imageflow', privileges: { standard: true, secure: true, supportFetchAPI: true } }]);
app.on('window-all-closed', () => {});
console.error('baseline: starting');
const args = process.argv.slice(2).filter((arg) => !arg.startsWith('--') || arg === '--cover');
const surface = args.includes('--cover');
const [dump, outFile] = args.filter((arg) => arg !== '--cover').slice(-2);
const id = '00000000-0000-4000-8000-000000000519';

// Electron holds `ready` back until an ES module main has finished evaluating: no top-level await.
void app.whenReady().then(main);
async function main() {
const bookFolder = JSON.parse(await readFile(join(dump, 'book.json'), 'utf8')).folder as string;
const started = performance.now();
const book = await loadProject(resolve(bookFolder), await mkdtemp(join(tmpdir(), 'imageflow-baseline-')), true);
const dist = resolve('dist');
const respond = (bytes: Uint8Array, type: string) => new Response(new Uint8Array(bytes), { headers: { 'Content-Type': type } });
protocol.handle('imageflow', async (request) => {
  const { host, pathname } = new URL(request.url);
  if (host !== 'render') return new Response(null, { status: 404 });
  if (/^\/assets\/[\w.-]+$/.test(pathname)) return net.fetch(pathToFileURL(join(dist, pathname)).href);
  const template = /^\/render\/[\w-]+\/template\/(.+)$/.exec(pathname);
  if (template) {
    const bytes = book.assets.files.get(template[1]);
    return bytes ? respond(bytes, assetTypes[extname(template[1]).toLowerCase()] ?? 'application/octet-stream') : new Response(null, { status: 404 });
  }
  const match = /^\/render\/([\w-]+)(?:\/(.*))?$/.exec(pathname);
  if (!match || match[1] !== id) return new Response(null, { status: 404 });
  const resource = match[2];
  if (!resource) return net.fetch(pathToFileURL(join(dist, 'index.html')).href);
  if (resource === 'data') return Response.json(renderData(book, id, 'export', undefined, 'imageflow://render'));
  const photo = /^(?:turned\/(\d+m?)\/)?(photo|proof-photo|thumb)\/([\w-]+)(?:\/([1-9]\d{0,5}))?$/.exec(resource);
  const orientation = photo?.[1] === undefined ? { rotation: 0 as const, mirror: false } : parseOrientation(photo[1]);
  const entry = photo && book.photos.get(photo[3]);
  if (entry && orientation) {
    return net.fetch(pathToFileURL(await photoFile(entry, photo[2] === 'thumb' ? 'thumb' : 'export', photo[4] ? Number(photo[4]) : undefined, 1, orientation)).href);
  }
  return new Response(null, { status: 404 });
});
try {
  const { bytes, errors, warnings } = await printBook('imageflow://render/render/' + id + (surface ? '?view=cover' : ''), bundledFontNames(book.assets.files),
    new AbortController().signal, (message) => console.error(message), surface ? 'cover' : undefined);
  await writeFile(outFile, bytes);
  console.log(JSON.stringify({ pdf: outFile, bytes: bytes.length, ms: Math.round(performance.now() - started),
    errors: errors.map((issue) => issue.message), warnings: warnings.map((issue) => issue.message) }, null, 2));
  app.exit(0);
} catch (error) {
  console.error(error);
  app.exit(1);
}
}
