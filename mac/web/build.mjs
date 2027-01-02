// Builds everything that the pages of the app load, into one folder that belongs to one build of the app:
//   node mac/web/build.mjs --out FOLDER [--release] [--dependencies LIST]
// It has a document for each page (`pages`), what they load in assets/, and pages.json, which says for each page what that is (`manifestOf`). A page of the app is opened by the name of its
// document, and none finds out from its address what it is. With `--release` the page of the sheet has no `window.__imageflowSheetTest`, with which the checks (mac/checks) read it
// (sheet/testHook.ts).
// LIST is the files it was made from (mac/dependencies.mjs), for Xcode. mac/bundle.sh gives the scratch folder of its target and configuration in DerivedData, so a development build and a release build that run at the same time share no file.
// Beside the folder is FOLDER.json: what it was made from and what is in it. While neither has changed, nothing is built: a change of Swift alone costs only the comparison.
import { createHash } from 'node:crypto';
import { existsSync } from 'node:fs';
import { mkdir, readdir, readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { writeDependencies } from '../dependencies.mjs';

const file = (name) => fileURLToPath(new URL(name, import.meta.url));
const root = file('../../');
/** Looked at whole, as a new file can take the place of another one in an import. What is imported from elsewhere is added by name. */
const sourceFolders = ['src', 'mac/web'];
const settings = ['tsconfig.json', 'package.json', 'package-lock.json', 'node_modules/.package-lock.json'];

/** The pages of the app, each with the document of its name: the sheet that is edited, the presentation, and the page that draws sheets with the code of a template. */
export const pages = ['editor', 'presentation', 'render'];

const hash = (bytes) => createHash('sha256').update(bytes).digest('hex');
async function filesIn(folder) {
  const entries = await readdir(folder, { recursive: true, withFileTypes: true });
  return entries.filter((entry) => entry.isFile() && entry.name !== '.DS_Store').map((entry) => join(entry.parentPath, entry.name)).sort();
}
/** The hash of each file by its path below `folder`; null for one that is not there. */
async function hashes(folder, files) {
  const found = await Promise.all(files.map(async (path) => [relative(folder, path), await readFile(path).then(hash, () => null)]));
  return Object.fromEntries(found.sort(([a], [b]) => (a < b ? -1 : 1)));
}
/** `imported`: what the last build read outside the source folders. */
async function inputs(imported) {
  const own = (await Promise.all(sourceFolders.map((folder) => filesIn(join(root, folder))))).flat();
  return hashes(root, [...new Set([...own, ...[...settings, ...imported].map((path) => join(root, path))])]);
}
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

async function isCurrent(out, release) {
  const made = await readFile(out + '.json', 'utf8').then(JSON.parse).catch(() => undefined);
  if (!made || !existsSync(out) || made.release !== release || made.node !== process.version) return false;
  return same(made.inputs, await inputs(made.imported)) && same(made.outputs, await hashes(out, await filesIn(out)));
}

/** What each page loads, sooner or later: `{ pages: { NAME: { document, files } } }`, by the manifest that Vite writes and the documents themselves. Throws for what does not fit together: a page or
 * a file that is missing, one that a document or a style names and its page does not have, and one that no page loads. */
export async function manifestOf(out, built) {
  const found = {}, here = new Set((await filesIn(out)).map((path) => relative(out, path)).filter((path) => !path.startsWith('.vite' + sep) && path !== 'pages.json'));
  for (const page of pages) {
    const document = page + '.html', files = new Set(), seen = new Set();
    const add = (key) => {
      const part = built[key];
      if (!part) throw new Error(`The build has no ${key}, which the page “${page}” needs.`);
      if (seen.has(key)) return;
      seen.add(key);
      for (const file of [part.file, ...part.css ?? [], ...part.assets ?? []]) files.add(file);
      for (const other of [...part.imports ?? [], ...part.dynamicImports ?? []]) add(other);
    };
    add(document);
    if (!here.has(document)) throw new Error(`The build has no ${document}.`);
    const named = [...(await readFile(join(out, document), 'utf8')).matchAll(/\b(?:src|href)="([^"]+)"/g)].map(([, address]) => [document, address]);
    for (const file of files) {
      if (!here.has(file)) throw new Error(`The build has no ${file}, which the page “${page}” loads.`);
      if (file.endsWith('.css')) for (const [, address] of (await readFile(join(out, file), 'utf8')).matchAll(/url\(\s*["']?([^"')]+)/g)) named.push([file, address]);
    }
    for (const [file, address] of named) if (!/^(?:data:|#)/.test(address) && !files.has(address.replace(/^\//, ''))) throw new Error(`${file} names ${address}, which is not in the list of the page “${page}”.`);
    found[page] = { document, files: [...files].sort() };
  }
  const loaded = new Set(Object.values(found).flatMap(({ document, files }) => [document, ...files])), left = [...here].filter((file) => !loaded.has(file));
  if (left.length) throw new Error('No page loads ' + left.join(', ') + '.');
  return { pages: found };
}

/** Builds the pages into `out`. Returns the files outside the source folders that this read. */
async function bundle(out, release) {
  const { build } = await import('vite'), read = new Set();
  await build({ configFile: file('./vite.config.ts'), logLevel: 'error', build: { outDir: out }, define: { __IMAGEFLOW_TEST_HOOK__: String(!release) },
    plugins: [{ name: 'imageflow-inputs', buildEnd() { for (const id of [...this.getModuleIds(), ...this.getWatchFiles()]) read.add(id.replace(/[?#].*$/, '')); } }] });
  const manifest = await manifestOf(out, JSON.parse(await readFile(join(out, '.vite/manifest.json'), 'utf8')));
  await rm(join(out, '.vite'), { recursive: true });
  await writeFile(join(out, 'pages.json'), JSON.stringify(manifest, null, 1) + '\n');
  return [...read].filter((path) => isAbsolute(path) && existsSync(path)).map((path) => relative(root, path)).filter((path) => !sourceFolders.some((folder) => path.startsWith(folder + sep))).sort();
}

/** Returns whether anything had to be built. The folder is whole or not there: it is made beside its place. */
export async function buildPages(out, { release = false } = {}) {
  if (await isCurrent(out, release)) return false;
  const partial = out + '.partial', before = await inputs([]);
  await mkdir(dirname(out), { recursive: true });
  await Promise.all([out, out + '.json', partial].map((path) => rm(path, { recursive: true, force: true })));
  await mkdir(partial);
  const { ctimeMs: began } = await stat(partial), imported = await bundle(partial, release), after = await inputs(imported);
  // A file that was saved meanwhile may be in it or not, so the next build looks again. What is imported from elsewhere is known only now, so its time tells: the system sets
  // that of the last change (ctime), which no program can set back.
  const saved = await Promise.all(imported.map((path) => stat(join(root, path)).then(({ ctimeMs }) => ctimeMs >= began, () => true)));
  const unchanged = Object.entries(before).every(([path, value]) => after[path] === value) && !saved.includes(true);
  const made = { release, node: process.version, imported, inputs: after, outputs: await hashes(partial, await filesIn(partial)) };
  await rename(partial, out);
  if (unchanged) await writeFile(out + '.json', JSON.stringify(made, null, 1) + '\n');
  return true;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { values } = parseArgs({ options: { out: { type: 'string' }, release: { type: 'boolean', default: false }, dependencies: { type: 'string' } } });
  if (!values.out) { console.error('Usage: node mac/web/build.mjs --out FOLDER [--release] [--dependencies LIST]'); process.exit(2); }
  const out = resolve(values.out);
  let built = await buildPages(out, values);
  // No FOLDER.json: a source was saved during the build. Xcode would take the state of now for what was built, so it is built once more.
  while (!existsSync(out + '.json')) built = await buildPages(out, values);
  if (values.dependencies) {
    const { imported } = JSON.parse(await readFile(out + '.json', 'utf8'));
    await writeDependencies(values.dependencies, [import.meta.filename, 'mac/dependencies.mjs', ...sourceFolders, ...settings, ...imported]);
  }
  console.log(built ? 'Built the pages of the app: ' + values.out : 'The pages of the app are up to date: ' + values.out);
}
