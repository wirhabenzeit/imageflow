// Writes an ImageFlow book as a folder the Swift shell serves on imageflow://render, so the spike needs no Node engine at
// render time: the render data an export frame asks for (`/data`), the compiled template (`/template/…`) and where each
// photo's original is. The shell makes the photo renditions itself, with ImageIO.
//
//   node spikes/swiftui-webkit/run.mjs dump <book folder> <out folder>
import { mkdir, rm, writeFile } from 'node:fs/promises';
import { dirname, join, resolve } from 'node:path';
import { loadProject, renderData } from '../../desktop/project';
import { bundledFontNames } from '../../desktop/fonts';

// The session id the shell loads (render URLs are /render/<uuid>, desktop/main.ts viewPath).
export const sessionId = '00000000-0000-4000-8000-000000000519';

const [bookFolder, outFolder] = process.argv.slice(2);
if (!bookFolder || !outFolder) throw new Error('Usage: dump-book <book folder> <out folder>');
const out = resolve(outFolder);
await rm(out, { recursive: true, force: true });
await mkdir(join(out, 'template'), { recursive: true });

const started = performance.now();
const book = await loadProject(resolve(bookFolder), join(out, 'cache'), true);
const data = renderData(book, sessionId, 'export', undefined, 'imageflow://render');
await writeFile(join(out, 'data.json'), JSON.stringify(data));
for (const [path, bytes] of book.assets.files) {
  const file = join(out, 'template', path);
  if (!file.startsWith(join(out, 'template') + '/')) throw new Error('Template path outside the folder: ' + path);
  await mkdir(dirname(file), { recursive: true });
  await writeFile(file, bytes);
}
const photos = Object.fromEntries([...book.photos].map(([id, photo]) =>
  [id, { original: photo.original, width: photo.width, height: photo.height, alpha: photo.alpha, passthrough: photo.passthrough }]));
await writeFile(join(out, 'book.json'), JSON.stringify({
  sessionId, folder: book.folder, title: book.project.title, templateHash: book.templateHash ?? null,
  fonts: bundledFontNames(book.assets.files), photos,
}, null, 2));
console.log(`Dumped ${book.photos.size} photos, ${book.assets.files.size} template files to ${out} in ${Math.round(performance.now() - started)} ms`);
