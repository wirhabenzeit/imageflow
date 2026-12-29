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

/** The npm packages that a script reaches through its imports, and the files on the way. */
async function reached(entry: string) {
  const { metafile } = await build({ entryPoints: [entry], bundle: true, write: false, metafile: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'silent' });
  const files = new Set<string>(), packages = new Set<string>(), visit = (file: string) => {
    if (files.has(file)) return;
    files.add(file);
    for (const { path, external } of metafile.inputs[file].imports) {
      if (!external) visit(path); else if (!isBuiltin(path)) packages.add(path);
    }
  };
  visit(entry);
  return { packages: [...packages], files: [...files] };
}

test('no npm package is loaded where the credentials of the native release are', async () => {
  // All that the job `sign-and-notarize-native` starts, which installs none (.github/workflows/release.yml), and what those scripts start.
  for (const script of ['mac/sign-update.mjs', 'mac/update-key.mjs', 'mac/credentials.mjs', 'mac/sign.mjs', 'mac/release.mjs', 'mac/checks/release.mjs', 'scripts/release-branch.mjs', 'scripts/release-secrets.mjs']) assert.deepEqual((await reached(script)).packages, [], script);
  assert.ok((await reached('mac/sign-update.mjs')).files.includes('scripts/release-app.mjs'), 'the imports are followed');
  assert.ok((await reached('mac/release.mjs')).files.includes('mac/notarize.mjs'));
  // The Electron app still has Apple notarize it with the package.
  assert.ok((await reached('scripts/notarize-mac.mjs')).packages.includes('@electron/notarize'));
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
