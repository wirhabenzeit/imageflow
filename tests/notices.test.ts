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
  const { readPackage } = await generator();
  const info = { name: 'tiny-lib', version: '1.2.3', license: 'Apache-2.0', repository: { type: 'git', url: 'git+https://github.com/example/tiny-lib.git' } };
  await withPackage(info, { 'LICENSE.md': 'Apache text', NOTICE: 'tiny-lib authors', 'license-check.js': '' }, async (directory) => {
    const entry = await readPackage(directory);
    assert.deepEqual({ ...entry, texts: entry.texts.map(({ file }: { file: string }) => file) },
      { name: 'tiny-lib', version: '1.2.3', licence: 'Apache-2.0', source: 'https://github.com/example/tiny-lib', texts: ['LICENSE.md', 'NOTICE'] });
  });
});

test('the Photobook starter holds a licence file for every package inside its published bundles', async () => {
  const { prebundled, starterLicences } = await generator();
  const folder = join('sample', 'starter', 'template', 'vendor', 'LICENSES');
  const manifest = JSON.parse(await readFile(join('sample', 'starter', 'template', 'vendor', 'manifest.json'), 'utf8'));
  const expected: Record<string, string> = starterLicences(JSON.parse(await readFile(join('scripts', 'notices', 'starter-vendor.json'), 'utf8')));
  const inside = [...new Set(Object.values(prebundled as Record<string, { packages: string[] }>).flatMap(({ packages }) => packages))];
  assert.deepEqual(Object.keys(expected).sort(), inside.map((name) => name.replace(/\//g, '__') + '.txt').sort());
  for (const [name, { verified }] of Object.entries(prebundled as Record<string, { verified: string }>)) {
    assert.equal(manifest.packages[name], verified, name + ': check the list of what is inside its published bundle (`prebundled`), then run node scripts/generate-notices.mjs --refresh-vendored');
  }
  // A dependency rebuild writes only the bundled packages' own files; the others come from --starter-licences.
  for (const [file, text] of Object.entries(expected)) {
    assert.equal(await readFile(join(folder, file), 'utf8').catch(() => ''), text, file + ': run node scripts/generate-notices.mjs --starter-licences');
  }
  const own = Object.values(manifest.licenses as Record<string, string>).map((file) => file.replace(/^LICENSES\//, ''));
  assert.deepEqual((await readdir(folder)).filter((name) => !name.startsWith('.')).sort(), [...own, ...Object.keys(expected)].sort(), 'no licence file of a package the starter no longer ships');
});
