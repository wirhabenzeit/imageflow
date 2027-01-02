// What a script phase of mac/ImageFlow.xcodeproj read, so that Xcode runs it again when any of that has changed, and only then. Xcode reads the list after the phase (its "dependency
// file", in the form of a makefile), which is why the phases do not have to name here and in the project what they use.
//   node mac/dependencies.mjs LIST PATH...      for the phases of mac/bundle.sh that are a shell script; the others call `writeDependencies`
import { readdir, realpath, stat, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));

/** The files and folders at and below these paths. Folders are in it for themselves: one changes when a file is added or removed. A path that is not there is in it too: a step that went
 * without it runs again when it is. */
async function everything(paths) {
  const found = new Set();
  const add = async (path) => {
    if (found.has(path)) return;
    found.add(path);
    const entry = await stat(path).catch(() => undefined);
    if (entry?.isDirectory()) await Promise.all((await readdir(path)).filter((name) => name !== '.DS_Store').map((name) => add(join(path, name))));
  };
  await Promise.all(paths.map((path) => add(resolve(root, path))));
  return [...found].sort();
}

/** `paths`: files, and folders with all that is in them, in the checkout or anywhere. Node itself is added, since another version may write something else. */
export async function writeDependencies(list, paths) {
  const escaped = (await everything([...paths, await realpath(process.execPath)])).map((path) => path.replace(/[ #\\]/g, '\\$&').replaceAll('$', '$$$$'));
  await writeFile(list, 'dependencies: \\\n  ' + escaped.join(' \\\n  ') + '\n');
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [list, ...paths] = process.argv.slice(2);
  if (!paths.length) { console.error('Usage: node mac/dependencies.mjs LIST PATH...'); process.exit(2); }
  await writeDependencies(list, paths);
}
