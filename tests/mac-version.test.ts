import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { versionPath, versionSettings } = await load('scripts/generate-version.mjs');

test('the version that Xcode reads is that of package.json', async () => {
  const { version } = JSON.parse(await readFile('package.json', 'utf8'));
  assert.equal(await readFile(versionPath, 'utf8'), versionSettings(version), 'run node scripts/generate-version.mjs');
});
