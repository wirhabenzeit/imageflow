// Reads the licence of a third-party package, for the native app's Acknowledgements.txt (mac/acknowledgements.mjs), and writes those of the packages inside the published
// bundles that the Photobook starter carries:
//
//   node scripts/generate-notices.mjs --refresh-vendored   rewrites scripts/notices/starter-vendor.json (needs npm)
//       and the licence files it holds in the Photobook starter's template/vendor/LICENSES/
//   node scripts/generate-notices.mjs --starter-licences   rewrites only those licence files, from the saved texts
//
// A package without a licence field or without a licence text stops the build; see `overrides` below.
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile, cp } from 'node:fs/promises';
import { execFile } from 'node:child_process';
import { tmpdir } from 'node:os';
import { basename, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const root = fileURLToPath(new URL('../', import.meta.url));
const data = join(root, 'scripts', 'notices');
const read = (path) => readFile(path, 'utf8');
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

/**
 * Packages that maplibre-gl and maplibre-contour already contain when they are published: their dist files are
 * bundles, so the starter's vendor/manifest.json names only the two packages themselves, and a dependency rebuild
 * writes only their two licence files (see starterLicences for the others).
 * maplibre-gl's list is the `sources` of its dist/maplibre-gl.js.map (5.24.1); maplibre-contour's (0.1.1) is the
 * packages its src/ imports, which its package.json lists as devDependencies. Their versions are those the template's
 * package-lock.json resolves; the published bundles may hold another patch version. tslib is not in the lockfile:
 * maplibre-gl's build inlines its helpers. Check the lists again when either version changes (tests/notices.test.ts
 * fails until `verified` matches), then run --refresh-vendored.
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
    // Named as the dependency rebuild names licence files (mac/Sources/TemplateCompiler/InstalledTemplatePackages.swift).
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

async function main() {
  if (process.argv.includes('--refresh-vendored')) return refreshVendored();
  if (process.argv.includes('--starter-licences')) return writeStarterLicences();
  throw new Error('Choose --refresh-vendored or --starter-licences.');
}
if (process.argv[1] === fileURLToPath(import.meta.url)) main().catch((error) => { console.error(error); process.exitCode = 1; });
