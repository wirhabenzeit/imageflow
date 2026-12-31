// Builds everything that the pages of the app load, into one folder that belongs to one build of the app:
//   node mac/web/build.mjs --out FOLDER [--release]
// It has index.html and assets/ (src/main.tsx by vite.config.ts: the frames that draw the sheets, and the presentation), sheet-editor.js and .css (sheet-editor.tsx, the page of a book's
// window) and presentation-bridge.js (for the page that presents a book). With `--release` the page of the sheet has no `window.__imageflowSheetTest`, with which the checks (mac/checks) read
// it (sheet/testHook.ts).
// mac/bundle.sh gives the scratch folder of its target and configuration in DerivedData, so a development build and a release build that run at the same time share no file.
// Beside the folder is FOLDER.json: what it was made from and what is in it. While neither has changed, nothing is built: a change of Swift alone costs only the comparison.
import { createHash } from 'node:crypto';
import { existsSync } from 'node:fs';
import { mkdir, readdir, readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import { dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';

const file = (name) => fileURLToPath(new URL(name, import.meta.url));
const root = file('../../');
/** Looked at whole, as a new file can take the place of another one in an import. What is imported from elsewhere is added by name. */
const sourceFolders = ['src', 'mac/web'];
const settings = ['index.html', 'vite.config.ts', 'tsconfig.json', 'package.json', 'package-lock.json', 'node_modules/.package-lock.json'];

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

/** Both builds, into `out`. Returns the files outside the source folders that they read. */
async function bundle(out, release) {
  const [{ build: esbuild }, { build: vite }] = await Promise.all([import('esbuild'), import('vite')]);
  const common = { bundle: true, logLevel: 'warning', absWorkingDir: root, metafile: true, platform: 'browser', format: 'iife', target: 'es2022' };
  const read = new Set();
  // First, as it empties the folder.
  await vite({ root, configFile: join(root, 'vite.config.ts'), logLevel: 'error', build: { outDir: out, emptyOutDir: true },
    plugins: [{ name: 'imageflow-inputs', buildEnd() { for (const id of [...this.getModuleIds(), ...this.getWatchFiles()]) read.add(id.replace(/[?#].*$/, '')); } }] });
  const built = await Promise.all([
    esbuild({ ...common, entryPoints: [file('./presentation-bridge.ts')], outfile: join(out, 'presentation-bridge.js') }),
    // As Vite builds the editor app: React for production, and no profile of the development server.
    esbuild({ ...common, entryPoints: [file('./sheet-editor.tsx')], outfile: join(out, 'sheet-editor.js'), jsx: 'automatic', minify: true,
      define: { 'process.env.NODE_ENV': '"production"', 'import.meta.env.IMAGEFLOW_PROFILE': 'undefined', 'import.meta.env.DEV': 'false',
        __IMAGEFLOW_TEST_HOOK__: String(!release) },
      loader: { '.woff2': 'dataurl', '.woff': 'dataurl', '.svg': 'dataurl', '.png': 'dataurl' } }),
  ]);
  for (const { metafile } of built) for (const path of Object.keys(metafile.inputs)) read.add(resolve(root, path));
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
  const { values } = parseArgs({ options: { out: { type: 'string' }, release: { type: 'boolean', default: false } } });
  if (!values.out) { console.error('Usage: node mac/web/build.mjs --out FOLDER [--release]'); process.exit(2); }
  const built = await buildPages(resolve(values.out), values);
  console.log(built ? 'Built the pages of the app: ' + values.out : 'The pages of the app are up to date: ' + values.out);
}
