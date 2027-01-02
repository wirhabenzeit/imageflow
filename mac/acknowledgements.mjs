// Writes the app's Acknowledgements.txt (Help › Acknowledgements): what is in the bundle and is not ImageFlow's own, with the licence texts each came with.
// mac/bundle.sh runs it when the licences of the agent helper and of Sparkle are in the bundle.
//   node mac/acknowledgements.mjs CONTENTS CEF-SDK LIST      LIST: the files that this read (mac/dependencies.mjs)
import { cp, mkdir, readFile, readdir, writeFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { join } from 'node:path';
import { readPackage } from '../scripts/generate-notices.mjs';
import { writeDependencies } from './dependencies.mjs';

const [contents, sdk, list] = process.argv.slice(2), licenses = join(contents, 'Resources/licenses');
const manifest = async (folder) => JSON.parse(await readFile(join(folder, 'package.json'), 'utf8'));

// The packages of the pages, and theirs: the `dependencies` of package.json, where nothing else is.
const packages = new Map();
async function add(name, within) {
  const folder = [within && join(within, 'node_modules', name), join('node_modules', name)].find((place) => place && existsSync(join(place, 'package.json')));
  if (!folder || packages.has(folder)) return;
  packages.set(folder, undefined);
  packages.set(folder, await readPackage(folder));
  for (const next of Object.keys((await manifest(folder)).dependencies ?? {})) await add(next, folder);
}
for (const name of Object.keys((await manifest('.')).dependencies ?? {})) await add(name);
const programs = [], programFolders = ['node_modules/@esbuild/darwin-arm64', 'node_modules/@typescript/typescript-darwin-arm64', 'node_modules/@types/react', 'node_modules/csstype'];
for (const folder of programFolders) {
  if (existsSync(folder)) programs.push(await readPackage(folder));
}

const line = '='.repeat(100), out = ['ImageFlow: acknowledgements', line, '', 'ImageFlow is released under the MIT License. It includes the software below, each part under its own licence.', ''];
const section = (title, texts) => out.push(line, title, line, '', ...texts.flatMap((text) => [text.replace(/\r\n?/g, '\n').trim(), '']));
await mkdir(join(licenses, 'chromium'), { recursive: true });
await cp(join(sdk, 'CREDITS.html'), join(licenses, 'chromium/CREDITS.html'));
section('Chromium Embedded Framework', [await readFile(join(sdk, 'LICENSE.txt'), 'utf8'),
  'It includes Chromium, whose own list of what it is made of is in the app: Contents/Resources/licenses/chromium/CREDITS.html (Show Package Contents in the Finder).']);
for (const { name, version, licence, texts } of [...programs, ...[...packages.values()].sort((a, b) => a.name.localeCompare(b.name, 'en'))]) {
  section(`${name} ${version} (${licence})`, texts.map(({ text }) => text));
}
for (const name of (await readdir(licenses)).sort()) {
  if (name === 'chromium') continue;
  const files = (await readdir(join(licenses, name))).sort();
  section(name, await Promise.all(files.map((file) => readFile(join(licenses, name, file), 'utf8'))));
}
await writeFile(join(contents, 'Resources/Acknowledgements.txt'), out.join('\n'));
await writeDependencies(list, [import.meta.filename, 'scripts/generate-notices.mjs', 'package.json', 'node_modules/.package-lock.json', 'node_modules/esbuild/LICENSE.md',
  join(sdk, 'LICENSE.txt'), join(sdk, 'CREDITS.html'), ...programFolders, ...packages.keys()]);
