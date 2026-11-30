import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// The generator is a build script: import it as the build does, not through the test bundle.
const script = pathToFileURL(resolve('scripts', 'generate-notices.mjs')).href;
const generator = () => import(script);

async function withPackage(info: object, files: Record<string, string>, run: (directory: string) => Promise<void>) {
  const work = await mkdtemp(join(tmpdir(), 'imageflow-notices-test-'));
  try {
    const directory = join(work, 'node_modules', 'tiny-lib');
    await mkdir(directory, { recursive: true });
    await writeFile(join(directory, 'package.json'), JSON.stringify(info));
    for (const [name, text] of Object.entries(files)) await writeFile(join(directory, name), text);
    await run(directory);
  } finally { await rm(work, { recursive: true, force: true }); }
}

test('a shipped package without a licence field stops the notices', async () => {
  const { readPackage } = await generator();
  await withPackage({ name: 'tiny-lib', version: '1.2.3' }, { LICENSE: 'Copyright tiny-lib authors' }, async (directory) => {
    await assert.rejects(readPackage(directory), /tiny-lib@1\.2\.3 ships in the app and declares no licence/);
  });
});

test('a shipped package without a licence text stops the notices', async () => {
  const { readPackage } = await generator();
  await withPackage({ name: 'tiny-lib', version: '1.2.3', license: 'MIT' }, { 'README.md': 'MIT' }, async (directory) => {
    await assert.rejects(readPackage(directory), /tiny-lib@1\.2\.3 ships in the app and has no licence text.*overrides/);
  });
  await withPackage({ name: 'tiny-lib', version: '1.2.3', license: 'MIT' }, { LICENSE: ' \n' }, async (directory) => {
    await assert.rejects(readPackage(directory), /has no licence text/);
  });
});

test('a package is recorded with its licence, source and every licence and notice file', async () => {
  const { readPackage, packageDirectory } = await generator();
  const info = { name: 'tiny-lib', version: '1.2.3', license: 'Apache-2.0', repository: { type: 'git', url: 'git+https://github.com/example/tiny-lib.git' } };
  await withPackage(info, { 'LICENSE.md': 'Apache text', NOTICE: 'tiny-lib authors', 'license-check.js': '' }, async (directory) => {
    const entry = await readPackage(directory);
    assert.deepEqual({ ...entry, texts: entry.texts.map(({ file }: { file: string }) => file) },
      { name: 'tiny-lib', version: '1.2.3', licence: 'Apache-2.0', source: 'https://github.com/example/tiny-lib', texts: ['LICENSE.md', 'NOTICE'] });
    assert.equal(packageDirectory(join(directory, 'dist', 'index.js')), directory);
    assert.equal(packageDirectory(join(directory, 'node_modules', '@scope', 'inner', 'index.js')), join(directory, 'node_modules', '@scope', 'inner'));
    assert.equal(packageDirectory(resolve('src', 'main.tsx')), undefined);
  });
});

test('the notices are grouped by licence and sorted, with the libvips paragraph above the LGPL packages', async () => {
  const { renderNotices } = await generator();
  const entry = (name: string, licence: string) => ({ name, version: '1.0.0', licence, source: '', parts: ['main process'], texts: [{ file: 'LICENSE', text: name + ' text\r\n' }] });
  const text = renderNotices({
    entries: [entry('zeta', 'MIT'), entry('alpha', 'MIT'), entry('@img/sharp-libvips-test', 'LGPL-3.0-or-later')].sort((a, b) => a.name.localeCompare(b.name)),
    libvips: { name: '@img/sharp-libvips-test', version: '1.0.0', vips: '8.0.0', library: 'node_modules/@img/sharp-libvips-test/lib/libvips-cpp.8.0.0.dylib', addon: 'node_modules/@img/sharp-test/lib/sharp-test.node' },
  }, { electron: '1.2.3' });
  const order = ['LICENSE.electron.txt', 'LGPL-3.0-or-later (1)', 'MIT (2): alpha 1.0.0, zeta 1.0.0', 'separate dynamic library',
    'sharp-libvips/tree/v1.0.0', 'Licence: LGPL-3.0-or-later', 'alpha text', 'zeta text'];
  // Paragraphs are wrapped, so compare with the line breaks taken out.
  const flat = text.replace(/\s+/g, ' ');
  let from = 0;
  for (const part of order) {
    const at = flat.indexOf(part, from);
    assert.ok(at >= 0, 'expected ' + JSON.stringify(part) + ' after position ' + from);
    from = at;
  }
  assert.ok(!text.includes('\r'));
});

test('the Photobook starter holds a licence file for every package inside its published bundles', async () => {
  const { prebundled, starterLicences } = await generator();
  const folder = join('sample', 'starter', 'template', 'vendor', 'LICENSES');
  const manifest = JSON.parse(await readFile(join('sample', 'starter', 'template', 'vendor', 'manifest.json'), 'utf8'));
  const expected: Record<string, string> = starterLicences(JSON.parse(await readFile(join('scripts', 'notices', 'starter-vendor.json'), 'utf8')));
  const inside = [...new Set(Object.values(prebundled as Record<string, { packages: string[] }>).flatMap(({ packages }) => packages))];
  assert.deepEqual(Object.keys(expected).sort(), inside.map((name) => name.replace(/\//g, '__') + '.txt').sort());
  // A dependency rebuild writes only the bundled packages' own files; the others come from --starter-licences.
  for (const [file, text] of Object.entries(expected)) {
    assert.equal(await readFile(join(folder, file), 'utf8').catch(() => ''), text, file + ': run node scripts/generate-notices.mjs --starter-licences');
  }
  const own = Object.values(manifest.licenses as Record<string, string>).map((file) => file.replace(/^LICENSES\//, ''));
  assert.deepEqual((await readdir(folder)).filter((name) => !name.startsWith('.')).sort(), [...own, ...Object.keys(expected)].sort(), 'no licence file of a package the starter no longer ships');
});
