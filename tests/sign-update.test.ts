import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { isBuiltin } from 'node:module';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { parseNativeUpdate } from '../src/update-feed';

const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { describeUpdate } = await load('mac/sign-update.mjs');
const { throwawayKey, verifyUpdate } = await load('mac/update-key.mjs');

/** The npm packages that a script reaches through its imports, and the files on the way. `atStart`: only what is loaded before its first line runs. */
async function reached(entry: string, atStart = false) {
  const { metafile } = await build({ entryPoints: [entry], bundle: true, write: false, metafile: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'silent' });
  const files = new Set<string>(), packages = new Set<string>(), visit = (file: string) => {
    if (files.has(file)) return;
    files.add(file);
    for (const { path, kind, external } of metafile.inputs[file].imports) {
      if (atStart && kind !== 'import-statement') continue;
      if (!external) visit(path); else if (!isBuiltin(path)) packages.add(path);
    }
  };
  visit(entry);
  return { packages: [...packages], files: [...files] };
}

test('no npm package is loaded where the key of the updates is', async () => {
  for (const script of ['mac/sign-update.mjs', 'mac/update-key.mjs']) assert.deepEqual((await reached(script)).packages, [], script);
  assert.ok((await reached('mac/sign-update.mjs')).files.includes('scripts/release-app.mjs'), 'the imports are followed');
  // This one needs packages, and takes the key out of its environment before it loads them. So does what starts it in the release job.
  for (const script of ['mac/release.mjs', 'mac/credentials.mjs']) assert.deepEqual((await reached(script, true)).packages, [], script);
  const { packages } = await reached('mac/release.mjs');
  assert.ok(packages.includes('@electron/notarize') && packages.includes('semver'), packages.join());
});

test('the file beside the ZIP is what the feed takes, with a signature that the app accepts', () => {
  const { privateKey, publicKey } = throwawayKey(), zip = Buffer.from('an archive');
  const info = { CFBundleShortVersionString: '1.2.0', CFBundleVersion: '1.2.999', LSMinimumSystemVersion: '15.0', SUPublicEDKey: publicKey };
  const about = describeUpdate(zip, info, { SPARKLE_ED_PRIVATE_KEY: privateKey });
  assert.deepEqual([about.version, about.build, about.minimumSystemVersion, about.size, about.sha256], ['1.2.0', '1.2.999', '15.0', zip.length, createHash('sha256').update(zip).digest('hex')]);
  assert.ok(verifyUpdate(zip, about.edSignature, publicKey));
  parseNativeUpdate({ ...about, url: 'https://example.invalid/a.zip', name: '1.2.0', notes: '', pub_date: '2027-01-01T00:00:00Z' });
  assert.throws(() => describeUpdate(zip, info, { SPARKLE_ED_PRIVATE_KEY: throwawayKey().privateKey }), /does not belong/);
  assert.throws(() => describeUpdate(zip, info, {}), /SPARKLE_ED_PRIVATE_KEY is required/);
});
