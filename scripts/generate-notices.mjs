// Writes THIRD-PARTY-NOTICES.txt: every third-party package and file the app ships, with its declared licence, its
// source and the licence texts the package itself provides. scripts/stage-desktop.mjs calls writeNotices for every
// staged and packaged app, so the file is build output (like .imageflow-sdk), never committed: what ships depends on
// the lockfile, the bundlers' module graphs and the platform the app is built for.
//
//   node scripts/generate-notices.mjs [staged app]     writes the file into a staged app (default .build/desktop)
//   node scripts/generate-notices.mjs --refresh-vendored   rewrites scripts/notices/starter-vendor.json (needs npm)
//       and the licence files it holds in the Photobook starter's template/vendor/LICENSES/
//   node scripts/generate-notices.mjs --starter-licences   rewrites only those licence files, from the saved texts
//
// Three sets are read:
//   a. the packages copied into the staged app (node_modules, the esbuild executable, the declarations in
//      authoring-types), found by scanning the staged folder;
//   b. the packages in the renderer, main-process, preload, type-check worker and MCP bridge bundles, from the
//      bundlers' module graphs, so transitive packages count and devDependencies that never reach a bundle do not;
//   c. files vendored in the repository that ship in the built-in templates: the Photobook starter's saved
//      dependency bundle (vendor/) and the fonts of every starter.
// A package without a licence field or without a licence text stops the build; see `overrides` below.
import { mkdir, mkdtemp, readFile, readdir, rm, stat, writeFile, cp } from 'node:fs/promises';
import { execFile } from 'node:child_process';
import { tmpdir } from 'node:os';
import { basename, dirname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const root = fileURLToPath(new URL('../', import.meta.url));
const data = join(root, 'scripts', 'notices');
export const noticesName = 'THIRD-PARTY-NOTICES.txt';
// Where the packaged app keeps Electron's own notices (scripts/package-mac.mjs copies them there).
export const electronNotices = { electron: 'LICENSE.electron.txt', chromium: 'LICENSES.chromium.html' };

const read = (path) => readFile(path, 'utf8');
const exists = (path) => stat(path).then(() => true, () => false);
const clean = (text) => text.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').replace(/[ \t]+$/gm, '').trim();
// LICENSE, LICENSE.md, LICENCE.txt, LICENSE-MIT, COPYING, NOTICE…, but no source file that happens to start the same way.
const licenceFile = /^(licen[cs]e|copying|notice)(?![^.-])(?!.*\.([cm]?[jt]s|json)$)/i;

/**
 * Manual overrides, for packages that publish no licence file of their own, or whose licence file describes more than
 * what ships. Each entry names the packages it applies to, says why, and returns the texts to use. A shipped package
 * that has no licence text and no entry here fails the build: add an entry only after reading the package.
 */
export const overrides = [
  {
    // The platform packages hold only the esbuild executable and a README. They are built from the same repository
    // and version as `esbuild`, whose LICENSE.md covers them.
    match: /^@esbuild\//,
    reason: 'publishes no licence file; the text is that of the esbuild package of the same version',
    async texts({ directory, info }) {
      const main = join(directory, '..', '..', 'esbuild');
      const version = JSON.parse(await read(join(main, 'package.json'))).version;
      if (version !== info.version) throw new Error(info.name + '@' + info.version + ' does not match esbuild@' + version + '.');
      return [{ file: 'esbuild/LICENSE.md', text: await read(join(main, 'LICENSE.md')) }];
    },
  },
  {
    // The package holds the prebuilt libvips library, versions.json and a README whose Licensing section lists the
    // libraries built into it. It declares LGPL-3.0-or-later and ships no copy of that licence, so the texts are the
    // FSF's own (scripts/notices/, from https://www.gnu.org/licenses/); LGPL 3 is written as additions to GPL 3.
    match: /^@img\/sharp-libvips-/,
    reason: 'publishes no licence file; the LGPL 3.0 and GPL 3.0 texts are the FSF\'s, the list of built-in libraries is the package\'s README',
    async texts({ directory }) {
      const readme = (await read(join(directory, 'README.md'))).replace(/\r\n?/g, '\n');
      const licensing = readme.slice(readme.search(/^## Licensing$/m));
      if (!/^## Licensing$/m.test(readme) || !/libvips/.test(licensing)) throw new Error('The README of ' + directory + ' no longer lists the licences of its libraries.');
      return [
        { file: 'README.md, Licensing', text: licensing.replace(/^## Licensing\n/, '') },
        { file: 'versions.json', text: await read(join(directory, 'versions.json')) },
        { file: 'GNU Lesser General Public License 3.0', text: await read(join(data, 'LGPL-3.0.txt')) },
        { file: 'GNU General Public License 3.0', text: await read(join(data, 'GPL-3.0.txt')) },
      ];
    },
  },
  {
    // Only Vite's small browser helpers reach the renderer (module preload, and the CommonJS interop helper of the
    // @rollup/plugin-commonjs Vite bundles). Vite's LICENSE.md continues with the licences of everything bundled into
    // its build tool, which does not ship; the helpers are covered by its first part, the MIT licence.
    match: 'vite',
    reason: 'LICENSE.md is cut before "Licenses of bundled dependencies": only Vite\'s browser helpers ship',
    async texts({ directory }) {
      const text = await read(join(directory, 'LICENSE.md'));
      const end = text.search(/^# Licenses of bundled dependencies/m);
      if (end < 0) throw new Error('Vite\'s LICENSE.md changed its layout; read it and update this override.');
      return [{ file: 'LICENSE.md', text: text.slice(0, end) }];
    },
  },
];

const override = (name) => overrides.find(({ match }) => typeof match === 'string' ? match === name : match.test(name));

function declaredLicence(info) {
  if (typeof info.license === 'string' && info.license.trim()) return info.license.trim();
  if (info.license && typeof info.license.type === 'string') return info.license.type;
  return undefined;
}

function repositoryUrl(info) {
  const value = typeof info.repository === 'string' ? info.repository : info.repository?.url;
  if (!value) return typeof info.homepage === 'string' ? info.homepage : '';
  const url = value.replace(/^git\+/, '').replace(/^(git|ssh):\/\/(git@)?/, 'https://').replace(/^git@github\.com:/, 'https://github.com/')
    .replace(/^github:/, 'https://github.com/').replace(/\.git$/, '');
  return /^[\w.-]+\/[\w.-]+$/.test(url) ? 'https://github.com/' + url : url;
}

/** Reads one package folder: name, version, declared licence, source and licence texts. Throws when one is missing. */
export async function readPackage(directory) {
  const info = JSON.parse(await read(join(directory, 'package.json')));
  const label = (info.name ?? directory) + '@' + (info.version ?? '?');
  if (typeof info.name !== 'string' || typeof info.version !== 'string') throw new Error(directory + ' has no package name or version.');
  const licence = declaredLicence(info);
  if (!licence) throw new Error(label + ' ships in the app and declares no licence in its package.json. Find out its licence before shipping it.');
  const manual = override(info.name);
  const files = (await readdir(directory)).filter((name) => licenceFile.test(name)).sort();
  const texts = manual ? await manual.texts({ directory, info })
    : await Promise.all(files.map(async (file) => ({ file, text: await read(join(directory, file)) })));
  if (!texts.length || texts.some(({ text }) => !clean(text))) {
    throw new Error(label + ' ships in the app and has no licence text (no LICENSE, LICENCE, COPYING or NOTICE file). ' +
      'Read the package and add an entry to `overrides` in scripts/generate-notices.mjs.');
  }
  return { name: info.name, version: info.version, licence, source: repositoryUrl(info), texts, ...(manual ? { note: manual.reason } : {}) };
}

/** The package folder a module path belongs to: the innermost one below a node_modules folder. */
export function packageDirectory(path) {
  const parts = resolve(path).split(sep);
  const index = parts.lastIndexOf('node_modules') + 1;
  if (!index || index >= parts.length) return undefined;
  return parts.slice(0, index + (parts[index].startsWith('@') ? 2 : 1)).join(sep);
}

/** Every package folder below a node_modules folder, nested ones included. */
async function installedPackages(modules) {
  const found = [];
  for (const entry of (await readdir(modules, { withFileTypes: true }).catch(() => [])).sort((a, b) => a.name.localeCompare(b.name))) {
    if (!entry.isDirectory() || entry.name.startsWith('.')) continue;
    // A scope folder can hold stray files (.DS_Store) beside its packages.
    const names = !entry.name.startsWith('@') ? [entry.name] : (await readdir(join(modules, entry.name), { withFileTypes: true }))
      .filter((sub) => sub.isDirectory() && !sub.name.startsWith('.')).map((sub) => join(entry.name, sub.name)).sort();
    for (const name of names) {
      found.push(join(modules, name));
      found.push(...await installedPackages(join(modules, name, 'node_modules')));
    }
  }
  return found;
}

// Set a: what staging copied.
async function stagedPackages(staged) {
  const shipped = [];
  for (const directory of await installedPackages(join(staged, 'node_modules'))) shipped.push({ directory, part: 'node_modules, loaded at run time' });
  // Packaging moves the esbuild executable from its platform package to Contents/Resources; it ships either way.
  const esbuild = join(root, 'node_modules', '@esbuild', process.platform + '-' + process.arch);
  if (!shipped.some(({ directory }) => basename(dirname(directory)) === '@esbuild')) shipped.push({ directory: esbuild, part: 'the esbuild executable' });
  const types = join(staged, 'authoring-types');
  for (const entry of (await readdir(types, { withFileTypes: true })).sort((a, b) => a.name.localeCompare(b.name))) {
    if (entry.isDirectory() && await exists(join(types, entry.name, 'package.json'))) {
      shipped.push({ directory: join(types, entry.name), part: 'type declarations for templates (also .imageflow-sdk in each built-in template)' });
    }
  }
  return shipped;
}

// Set b: the bundlers' module graphs. Nothing is written; the bundles themselves come from staging and `vite build`.
async function bundledPackages(mainBuild) {
  const { build } = await import('esbuild');
  const { mcpBuild } = await import('./build-mcp.mjs');
  const graph = async (options, part) => {
    // The metafile's paths are relative to the working directory, so it is set to the folder they are resolved against.
    const result = await build({ ...options, absWorkingDir: root, write: false, metafile: true, logLevel: 'silent' });
    const inputs = Object.values(result.metafile.outputs).flatMap((output) => Object.keys(output.inputs));
    return inputs.map((input) => ({ directory: packageDirectory(resolve(root, input)), part })).filter(({ directory }) => directory);
  };
  const { build: viteBuild } = await import('vite');
  const renderer = [await viteBuild({ root, configFile: join(root, 'vite.config.ts'), logLevel: 'silent', build: { write: false } })].flat();
  const modules = renderer.flatMap(({ output }) => output).flatMap((chunk) => chunk.type === 'chunk' ? Object.keys(chunk.modules) : []);
  const part = 'editor and render pages';
  return [
    ...await graph(mainBuild, 'main process'),
    ...await graph(mcpBuild(join(root, '.build', 'mcp-bridge.cjs'), '0.0.0'), 'MCP bridge'),
    ...modules.map((id) => {
      // Vite's own helpers are virtual modules: they have no path below node_modules.
      if (/^\0(vite\/|commonjsHelpers\.js)/.test(id)) return { directory: join(root, 'node_modules', 'vite'), part: part + ' (build helpers)' };
      return { directory: packageDirectory(id.replace(/^\0/, '').replace(/\?.*$/, '')), part };
    }).filter(({ directory }) => directory),
  ];
}

/**
 * Packages that maplibre-gl and maplibre-contour already contain when they are published: their dist files are
 * bundles, so the starter's vendor/manifest.json names only the two packages themselves, and a dependency rebuild
 * writes only their two licence files (see starterLicences for the others).
 * maplibre-gl's list is the `sources` of its dist/maplibre-gl.js.map (5.24.1); maplibre-contour's (0.1.1) is the
 * packages its src/ imports, which its package.json lists as devDependencies. Their versions are those the template's
 * package-lock.json resolves; the published bundles may hold another patch version. tslib is not in the lockfile:
 * maplibre-gl's build inlines its helpers. Check the lists again when either version changes (the generator stops
 * until `verified` matches), then run --refresh-vendored.
 */
export const prebundled = {
  'maplibre-gl': { verified: '5.24.1', packages: [
    '@mapbox/point-geometry', '@mapbox/tiny-sdf', '@mapbox/unitbezier', '@mapbox/vector-tile', '@mapbox/whoots-js',
    '@maplibre/geojson-vt', '@maplibre/maplibre-gl-style-spec', '@maplibre/mlt', '@maplibre/vt-pbf', 'earcut', 'gl-matrix',
    'kdbush', 'murmurhash-js', 'pbf', 'potpack', 'tinyqueue', 'tslib',
  ] },
  'maplibre-contour': { verified: '0.1.1', packages: ['@mapbox/vector-tile', 'pbf'] },
};
const starterTemplate = join(root, 'sample', 'starter', 'template');

/**
 * The licence files of the packages in `prebundled`, by file name in the starter's template/vendor/LICENSES/, from the
 * texts saved in scripts/notices/starter-vendor.json. They are in the template so that a book made from the starter,
 * and a template exported from one, carries them. A dependency rebuild of the starter replaces vendor/ and leaves them
 * out: write them again with --starter-licences (tests/notices.test.ts fails until then).
 */
export function starterLicences(saved) {
  const hosts = new Map();
  for (const [host, { packages }] of Object.entries(prebundled)) for (const name of packages) hosts.set(name, [...hosts.get(name) ?? [], host]);
  return Object.fromEntries([...hosts].sort(([a], [b]) => a.localeCompare(b)).map(([name, inside]) => {
    const record = saved.packages[name];
    if (!record?.texts?.length) throw new Error('scripts/notices/starter-vendor.json has no licence text for ' + name + '. Run node scripts/generate-notices.mjs --refresh-vendored.');
    const heading = name + (record.version ? ' ' + record.version : '') + ' (' + record.licence + '), inside the published bundle of ' + inside.join(' and ') +
      (record.note ? '; ' + record.note : '') + '.';
    // Named as the dependency rebuild names licence files (desktop/dependencies.ts).
    return [name.replace(/\//g, '__') + '.txt', [heading, ...record.texts.map(({ text }) => text)].join('\n\n') + '\n'];
  }));
}
async function writeStarterLicences() {
  const files = starterLicences(JSON.parse(await read(join(data, 'starter-vendor.json'))));
  const folder = join(starterTemplate, 'vendor', 'LICENSES');
  await mkdir(folder, { recursive: true });
  // A package that left the bundles leaves no licence file behind; the bundled packages' own files stay.
  const own = Object.values(JSON.parse(await read(join(starterTemplate, 'vendor', 'manifest.json'))).licenses ?? {}).map((file) => basename(file));
  for (const file of await readdir(folder)) if (file.endsWith('.txt') && !(file in files) && !own.includes(file)) await rm(join(folder, file));
  for (const [file, text] of Object.entries(files)) await writeFile(join(folder, file), text);
  console.log('Wrote ' + Object.keys(files).length + ' licence files to ' + relative(root, join(starterTemplate, 'vendor', 'LICENSES')));
}
const fontFamilies = {
  inter: { name: 'Inter', source: 'https://github.com/rsms/inter' },
  'source-serif-4': { name: 'Source Serif 4', source: 'https://github.com/adobe-fonts/source-serif' },
};

// Set c: files vendored in the repository.
async function vendoredFiles() {
  const entries = [];
  const manifest = JSON.parse(await read(join(starterTemplate, 'vendor', 'manifest.json')));
  const lock = JSON.parse(await read(join(starterTemplate, 'package-lock.json'))).packages;
  const saved = JSON.parse(await read(join(data, 'starter-vendor.json')));
  for (const [name, version] of Object.entries(manifest.packages)) {
    const licence = manifest.licenseNames?.[name];
    const file = manifest.licenses[name];
    if (!licence || !file?.startsWith('LICENSES/')) throw new Error('The Photobook starter bundles ' + name + ' without a licence name or text in vendor/manifest.json.');
    entries.push({ name, version, licence, source: saved.sources[name] ?? '', part: 'Photobook starter template (vendor/)',
      texts: [{ file: 'vendor/' + file, text: await read(join(starterTemplate, 'vendor', file)) }] });
    const inside = prebundled[name];
    if (inside && inside.verified !== version) {
      throw new Error('The Photobook starter now bundles ' + name + '@' + version + ', but the list of packages inside its published bundle was checked for ' +
        inside.verified + '. Check `prebundled` in scripts/generate-notices.mjs, then run node scripts/generate-notices.mjs --refresh-vendored.');
    }
  }
  const unknown = Object.keys(prebundled).filter((name) => !(name in manifest.packages));
  if (unknown.length) throw new Error('`prebundled` in scripts/generate-notices.mjs names ' + unknown.join(', ') + ', which the Photobook starter no longer bundles.');
  const hosts = new Map();
  for (const [host, { packages }] of Object.entries(prebundled)) for (const name of packages) hosts.set(name, [...hosts.get(name) ?? [], host]);
  for (const [name, inside] of [...hosts].sort(([a], [b]) => a.localeCompare(b))) {
    const record = saved.packages[name];
    const locked = lock['node_modules/' + name];
    // Only tslib may be missing from the lockfile (see `prebundled`); any other package must be there, at the saved version.
    if (!record || (locked ? locked.version !== record.version : name !== 'tslib')) {
      throw new Error('scripts/notices/starter-vendor.json has no licence text for ' + name + '@' + (locked?.version ?? '?') +
        ', which the Photobook starter ships inside ' + inside.join(' and ') + '. Run node scripts/generate-notices.mjs --refresh-vendored.');
    }
    entries.push({ ...record, name, part: 'Photobook starter template, inside the published bundle of ' + inside.join(' and ') });
  }
  // Fonts: every font file of a starter needs the licence text of its family beside it.
  const fonts = new Map();
  for (const { folder } of JSON.parse(await read(join(root, 'sample', 'starters.json')))) {
    const directory = join(root, 'sample', folder, 'template', 'fonts');
    for (const file of (await readdir(directory).catch(() => [])).sort()) {
      if (!/\.(woff2?|ttf|otf)$/.test(file)) continue;
      const family = Object.keys(fontFamilies).find((prefix) => file.startsWith(prefix + '-'));
      if (!family) throw new Error('sample/' + folder + '/template/fonts/' + file + ' is a font scripts/generate-notices.mjs does not know. Add its family and licence text.');
      const licence = join(directory, family + '-OFL.txt');
      if (!await exists(licence)) throw new Error('sample/' + folder + '/template/fonts/ ships ' + fontFamilies[family].name + ' without ' + family + '-OFL.txt.');
      const text = clean(await read(licence));
      const known = fonts.get(family);
      if (known && known.text !== text) throw new Error('The starters carry different copies of ' + family + '-OFL.txt.');
      fonts.set(family, { text, folders: [...new Set([...known?.folders ?? [], folder])] });
    }
  }
  for (const [family, { text, folders }] of [...fonts].sort(([a], [b]) => a.localeCompare(b))) {
    entries.push({ ...fontFamilies[family], version: '', licence: 'OFL-1.1', part: 'fonts of the built-in templates (' + folders.join(', ') + ')',
      texts: [{ file: 'template/fonts/' + family + '-OFL.txt', text }] });
  }
  return entries;
}

/** What the libvips package holds, as found on disk: the shared library and the addon that loads it by name. */
async function observeLibvips(staged) {
  const scope = join(staged, 'node_modules', '@img');
  const names = (await readdir(scope).catch(() => [])).sort();
  const libvips = names.find((name) => name.startsWith('sharp-libvips-'));
  if (!libvips) return undefined;
  const addon = names.find((name) => name === libvips.replace('sharp-libvips-', 'sharp-'));
  const binary = addon && (await readdir(join(scope, addon, 'lib'))).sort().find((name) => name.endsWith('.node'));
  const loaded = binary && await readFile(join(scope, addon, 'lib', binary));
  // sharp's addon must name the library as a dependency to load at run time; if it does not, libvips is linked
  // into it some other way and the paragraph below would be untrue. Of several files (a symlink beside the
  // versioned library), the one the addon names is taken.
  const library = loaded && (await readdir(join(scope, libvips, 'lib'))).sort()
    .find((name) => /^libvips-cpp\..*(dylib|so[.\d]*|dll)$/.test(name) && loaded.includes(name));
  if (!library) {
    throw new Error('@img/' + libvips + ' no longer ships libvips as a shared library that sharp\'s addon loads by name. ' +
      'Look at the package and rewrite the LGPL paragraph in scripts/generate-notices.mjs to say what is true.');
  }
  const info = JSON.parse(await read(join(scope, libvips, 'package.json')));
  const versions = JSON.parse(await read(join(scope, libvips, 'versions.json')));
  return { name: info.name, version: info.version, vips: versions.vips, library: 'node_modules/@img/' + libvips + '/lib/' + library,
    addon: 'node_modules/@img/' + addon + '/lib/' + binary };
}

const rule = (character) => character.repeat(100);
function wrap(text, width = 100) {
  const lines = [''];
  for (const word of text.split(/\s+/)) {
    const line = lines[lines.length - 1];
    if (line && line.length + 1 + word.length > width) lines.push(word); else lines[lines.length - 1] = line ? line + ' ' + word : word;
  }
  return lines.join('\n');
}

/** Collects the three sets and merges them by package and version. `mainBuild` is the esbuild options of the main process. */
export async function collectNotices(staged, mainBuild) {
  const shipped = [...await stagedPackages(staged), ...await bundledPackages(mainBuild)];
  const packages = new Map();
  const counts = { staged: new Set(), bundled: new Set(), vendored: new Set() };
  const cache = new Map();
  for (const { directory, part } of shipped) {
    if (!cache.has(directory)) cache.set(directory, await readPackage(directory));
    const entry = cache.get(directory);
    const key = entry.name + '@' + entry.version;
    (directory.startsWith(staged + sep) || part === 'the esbuild executable' ? counts.staged : counts.bundled).add(key);
    const known = packages.get(key) ?? { ...entry, parts: [] };
    if (!known.parts.includes(part)) known.parts.push(part);
    packages.set(key, known);
  }
  for (const entry of await vendoredFiles()) {
    const key = entry.name + '@' + entry.version;
    counts.vendored.add(key);
    const known = packages.get(key) ?? { ...entry, parts: [] };
    known.parts.push(entry.part);
    packages.set(key, known);
  }
  const entries = [...packages.values()].sort((a, b) => a.name.localeCompare(b.name, 'en') || a.version.localeCompare(b.version, 'en', { numeric: true }));
  return { entries, libvips: await observeLibvips(staged),
    counts: { staged: counts.staged.size, bundled: counts.bundled.size, vendored: counts.vendored.size, total: entries.length } };
}

/** The text of the notices file: grouped by declared licence, sorted, the same for the same inputs. */
export function renderNotices({ entries, libvips }, { electron }) {
  const groups = new Map();
  for (const entry of entries) groups.set(entry.licence, [...groups.get(entry.licence) ?? [], entry]);
  const licences = [...groups.keys()].sort((a, b) => a.localeCompare(b, 'en'));
  const title = (entry) => entry.name + (entry.version ? ' ' + entry.version : '');
  const out = ['ImageFlow: third-party notices', rule('='), '',
    wrap('ImageFlow is released under the MIT License. It includes the third-party software and fonts listed below, each under its own ' +
      'licence. The list is generated when the app is built (scripts/generate-notices.mjs) from the packages copied into the app, the ' +
      'packages in its bundled code, and the files its built-in templates carry. For each one it gives the version, the licence the ' +
      'package declares, where its source is published, and the licence texts the package itself provides.'), '',
    wrap('Electron and Chromium. ImageFlow runs on Electron ' + electron + ', which includes Chromium, Node.js and the libraries they use, ' +
      'among them FFmpeg as a separate library (libffmpeg.dylib). Their notices are not repeated here. They are in the app bundle, in ' +
      'ImageFlow.app/Contents/Resources: ' + electronNotices.electron + ' (Electron) and ' + electronNotices.chromium +
      ' (Chromium and everything it includes). In Finder, choose Show Package Contents on the app to reach them. Source: ' +
      'https://github.com/electron/electron/tree/v' + electron), '',
    'Contents', rule('-'), ''];
  for (const licence of licences) out.push(wrap(licence + ' (' + groups.get(licence).length + '): ' + groups.get(licence).map(title).join(', ')), '');
  for (const licence of licences) {
    out.push(rule('='), licence, rule('='), '');
    if (libvips && groups.get(licence).some((entry) => entry.name === libvips.name)) {
      out.push(wrap('libvips ' + libvips.vips + ' and the libraries built into it come from the package ' + libvips.name + ' ' + libvips.version +
        '. ImageFlow distributes that package as published on npm: the library is one separate dynamic library, ' + libvips.library +
        ' (in a packaged app below ImageFlow.app/Contents/Resources/app.asar.unpacked/), and it is not linked into ImageFlow\'s own code. ' +
        'sharp\'s addon (' + libvips.addon + ') loads it by name at run time, so the file can be replaced with another build of the library. ' +
        'ImageFlow does not change the library; signing the app adds a code signature to the file, and an app whose library was replaced ' +
        'has to be signed again before macOS runs it. The scripts that build the package, and through them the source of libvips and of ' +
        'each library in the table below at the versions listed, are at https://github.com/lovell/sharp-libvips/tree/v' + libvips.version +
        '; libvips itself is at https://github.com/libvips/libvips/tree/v' + libvips.vips), '');
    }
    for (const entry of groups.get(licence)) {
      out.push(rule('-'), title(entry), 'Licence: ' + entry.licence, 'Source: ' + (entry.source || 'not declared by the package'),
        'Shipped in: ' + entry.parts.join('; '), ...(entry.note ? [wrap('Note: ' + entry.note)] : []), rule('-'), '');
      for (const { file, text } of entry.texts) out.push('[' + file + ']', '', clean(text), '');
    }
  }
  return out.join('\n');
}

/** Writes the notices of a staged app into it and returns what was counted. */
export async function writeNotices(staged, mainBuild) {
  const notices = await collectNotices(resolve(staged), mainBuild);
  const { devDependencies } = JSON.parse(await read(join(root, 'package.json')));
  await writeFile(join(staged, noticesName), renderNotices(notices, { electron: devDependencies.electron }));
  return notices;
}

// The licence texts of the packages inside maplibre-gl's and maplibre-contour's published bundles are not in the
// repository's node_modules (the template's packages are installed only to rebuild vendor/), so they are saved in
// scripts/notices/starter-vendor.json. This installs the template's lockfile into a temporary folder and rewrites it.
async function refreshVendored() {
  const run = promisify(execFile);
  const work = await mkdtemp(join(tmpdir(), 'imageflow-notices-'));
  try {
    for (const name of ['package.json', 'package-lock.json', 'packages']) await cp(join(starterTemplate, name), join(work, name), { recursive: true });
    await run('npm', ['ci', '--ignore-scripts', '--no-audit', '--no-fund'], { cwd: work });
    const modules = join(work, 'node_modules');
    const tslib = JSON.parse(await read(join(modules, 'maplibre-gl', 'package.json'))).devDependencies.tslib;
    await run('npm', ['install', '--no-save', '--ignore-scripts', '--no-audit', '--no-fund', 'tslib@' + tslib], { cwd: work });
    const saved = { sources: {}, packages: {} };
    for (const name of Object.keys(prebundled).sort()) saved.sources[name] = repositoryUrl(JSON.parse(await read(join(modules, name, 'package.json'))));
    for (const name of [...new Set(Object.values(prebundled).flatMap(({ packages }) => packages))].sort()) {
      const directory = join(modules, name);
      const info = JSON.parse(await read(join(directory, 'package.json')));
      const licence = declaredLicence(info);
      if (!licence) throw new Error(name + ' declares no licence.');
      let texts = await Promise.all((await readdir(directory)).filter((file) => licenceFile.test(file)).sort()
        .map(async (file) => ({ file, text: clean(await read(join(directory, file))) })));
      let note;
      if (!texts.length) {
        // murmurhash-js publishes its MIT licence only as the last section of its README.
        const readme = await read(join(directory, 'README.md')).catch(() => '');
        const start = readme.search(/^#+ Licen[cs]e/m);
        if (start < 0) throw new Error(name + '@' + info.version + ' has no licence file and no licence section in its README.');
        texts = [{ file: 'README.md, License', text: clean(readme.slice(start)) }];
        note = 'publishes no licence file; the text is the License section of its README';
      }
      // The range resolves to a newer tslib over time, and maplibre-gl does not record which one its build inlined.
      if (name === 'tslib') note = 'version not recorded: maplibre-gl inlines these helpers when it is built and declares tslib ' + tslib;
      saved.packages[name] = { version: name === 'tslib' ? '' : info.version, licence, source: repositoryUrl(info), texts, ...(note ? { note } : {}) };
    }
    await writeFile(join(data, 'starter-vendor.json'), JSON.stringify(saved, null, 2) + '\n');
    console.log('Updated ' + relative(root, join(data, 'starter-vendor.json')));
    await writeStarterLicences();
  } finally { await rm(work, { recursive: true, force: true }); }
}

// Not awaited at the top level: stage-desktop.mjs imports this module, and may only be imported once it has loaded.
async function main() {
  if (process.argv.includes('--refresh-vendored')) return refreshVendored();
  if (process.argv.includes('--starter-licences')) return writeStarterLicences();
  const staged = resolve(process.argv[2] ?? join(root, '.build', 'desktop'));
  if (!await exists(join(staged, 'node_modules'))) throw new Error('No staged app in ' + staged + '. Run npm run build && node scripts/stage-desktop.mjs, which also writes the notices.');
  const { mainBuild } = await import('./stage-desktop.mjs');
  const { entries, counts } = await writeNotices(staged, mainBuild(staged));
  const licences = new Map();
  for (const { licence } of entries) licences.set(licence, (licences.get(licence) ?? 0) + 1);
  console.log(join(staged, noticesName) + ': ' + counts.total + ' entries (' + counts.staged + ' copied into the app, ' + counts.bundled +
    ' in bundles, ' + counts.vendored + ' vendored). ' + [...licences].sort().map(([licence, count]) => licence + ': ' + count).join(', '));
}
if (process.argv[1] === fileURLToPath(import.meta.url)) main().catch((error) => { console.error(error); process.exitCode = 1; });
