// The Electron app's own code, for the tests of mac/Sources/Pictures: nothing here re-states its rules.
//   node make.mjs                              writes store/ and golden.json, which are committed
//   node make.mjs check <store> <file> <renditions>   reads a store Swift wrote, and makes a thumbnail of a file
// It needs the repository's node_modules (sharp, esbuild).
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import sharp from 'sharp';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../../..');
await mkdir(join(root, '.build'), { recursive: true });
const out = await mkdtemp(join(root, '.build', 'pictures-'));
// Rendition keys hold a file's inode and times, so for the golden ones every file has the same stamp. `proxyPhoto` and
// `originalPhoto`, which make two of the three, are not exported: only the bundle here sees them.
const stamp = '123456789:4242:1700000000000000000:1700000000000000001';
const golden = process.argv[2] !== 'check';
const fixed = { name: 'fixed', setup({ onLoad }) {
  onLoad({ filter: /[/]desktop[/]file-stamp\.ts$/ }, () => ({ contents: `export const fileStamp = () => '${stamp}';`, loader: 'ts' }));
  onLoad({ filter: /[/]desktop[/]project\.ts$/ }, async ({ path }) => ({ contents: await readFile(path, 'utf8') + '\nexport { proxyPhoto, originalPhoto };', loader: 'ts', resolveDir: dirname(path) }));
} };
let desktop;
try {
  await build({ stdin: { resolveDir: root, contents: `
    export { ProxyStore } from './desktop/proxy-store';
    export { compactPreview, strippedPreview, visibleChange } from './desktop/provided-photos';
    export { photosRevisions, photosFacts, photosFailure } from './desktop/providers/photos';
    export { captureTime, lightroomFacts } from './desktop/providers/lightroom';
    export { photoRowSchema } from './desktop/lightroom/protocol';
    export { photoDetails, photoFile } from './desktop/photos';` + (golden ? `
    export { proxyPhoto, originalPhoto } from './desktop/project'; export { configureProxyStore } from './desktop/proxy-store';` : '') },
    plugins: golden ? [fixed] : [],
    bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: join(out, 'desktop.mjs'), logLevel: 'error' });
  desktop = await import(pathToFileURL(join(out, 'desktop.mjs')));
} finally { await rm(out, { recursive: true, force: true }); }

const sha = (bytes) => createHash('sha256').update(bytes).digest('hex');
if (!golden) {
  const [folder, file, renditions] = process.argv.slice(3);
  const names = await readdir(folder);
  const store = await desktop.ProxyStore.at(folder), read = {};
  for (const name of names) {
    const digest = name.slice(0, 64), path = await store.path(digest);
    const { width, height, format } = await sharp(path, { failOn: 'warning' }).metadata();
    await sharp(path, { failOn: 'warning' }).toBuffer();
    read[digest] = { name: basename(path), width, height, format };
  }
  // The app reads an original by its real path.
  const original = await realpath(file), details = await desktop.photoDetails(original, null);
  const thumb = await desktop.photoFile({ ...details, original, cache: renditions }, 'thumb');
  console.log(JSON.stringify({ read, key: details.key, thumb: basename(thumb) }));
} else {
  const folder = join(here, 'store');
  await rm(folder, { recursive: true, force: true });
  const store = await desktop.ProxyStore.at(folder);
  // A gradient with a disc, small enough to commit.
  const picture = (width, height, a, b) => sharp(Buffer.from(`<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}"><defs><linearGradient id="g"><stop stop-color="${a}"/><stop offset="1" stop-color="${b}"/></linearGradient></defs><rect width="100%" height="100%" fill="url(#g)"/><circle cx="50%" cy="40%" r="60" fill="#fff"/></svg>`));
  const landscape = await picture(480, 320, '#204080', '#f0a040').withMetadata({ exif: { IFD0: { Copyright: 'fixture' } } }).jpeg({ quality: 95 }).toBuffer();
  const compact = await desktop.compactPreview(landscape);
  const clear = await sharp({ create: { width: 160, height: 240, channels: 4, background: { r: 200, g: 40, b: 40, alpha: 0.5 } } }).png().toBuffer();
  await store.put(sha(compact), compact);
  await store.put(sha(clear), clear);
  // A sync proxy of a file photo: under the original's digest, which its own bytes do not have.
  const original = sha('an original');
  await store.put(original, await picture(300, 400, '#103010', '#90d090').jpeg({ quality: 80 }).toBuffer());
  await writeFile(join(here, 'landscape.jpg'), landscape);

  const photos = [
    { width: 4032, height: 3024 },
    { width: 6000, height: 4000, created: 1718000000123, offsetMinutes: 120, adjusted: 1718000500000, base: 'raw', caption: 'Zürich – Überfahrt', filename: 'IMG_1.HEIC', type: 'public.heic', favorite: true, keywords: [' sea ', '', 'boat'], latitude: 47.25, longitude: 8.5 },
    { width: 100, height: 200, created: -86400000.5, offsetMinutes: -210, adjusted: 1718000500123.25, caption: '  ', offsetGuessed: true },
  ].map((row) => ({ row, revisions: desktop.photosRevisions(row), facts: desktop.photosFacts(row) }));
  const failures = ['PHPhotosErrorDomain:3164', 'PHPhotosErrorDomain:3114', 'PHPhotosErrorDomain:3142', 'PHPhotosErrorDomain:3303', 'PHPhotosErrorDomain:3311', 'NSCocoaErrorDomain:-1', 'Other:1']
    .map((code) => ({ code, ...desktop.photosFailure(Object.assign(new Error('Message'), { code })) }));
  const base = { uuid: '6A0D2D52-0D4E-4B1E-9B9B-000000000001', revision: 'r', width: 6000, height: 4000 };
  const lightroom = [
    base,
    { ...base, captured: '2026-06-01T09:30:00+02:00', orientation: 'AB', fileName: 'DSC_1.ARW', cameraMake: 'SONY', cameraModel: 'ILCE-7M3', title: 'A title', caption: ' ', copyright: '© me', creator: 'someone', altText: 'Alt', gps: { latitude: -1.5, longitude: 2 }, rating: 3, pickStatus: -1, colorNameForLabel: 'red', label: 'To print' },
    { ...base, captured: '2026-06-01T09:30Z', creator: 'someone', rating: 0, pickStatus: 1, colorNameForLabel: 'grey' },
  ].map((row) => ({ row, facts: desktop.lightroomFacts(desktop.photoRowSchema.parse(row)) }));
  // The keys the app names renditions with: of a stored preview, of a file and of the book's own copy of an original.
  process.chdir(here);
  await desktop.configureProxyStore(folder);
  const digest = sha(compact), book = { photoIndex: { a: {} }, cache: '' }, fact = { digest, width: 480, height: 320 };
  const keys = { digest, stamp, path: 'landscape.jpg',
    preview: (await desktop.proxyPhoto(book, 'a', fact)).key,
    original: (await desktop.photoDetails('landscape.jpg')).key,
    stored: (await desktop.originalPhoto(book, 'a', fact, { pinned: 'landscape.jpg', stored: { digest } })).key };
  const all = {
    store: { landscape: sha(compact), clear: sha(clear), original },
    stripped: sha(desktop.strippedPreview(landscape)),
    photos, failures, lightroom, keys,
  };
  await writeFile(join(here, 'golden.json'), JSON.stringify(all, null, 1) + '\n');
}
