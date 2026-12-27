import assert from 'node:assert/strict';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';

// Loaded as they are: bundled into this file, each would take itself for the script that was started.
const load = (path: string) => import(pathToFileURL(resolve(path)).href);
const { identityHash } = await load('scripts/mac-signing-identity.mjs');
const { refusePublished } = await load('mac/credentials.mjs');

const [a, b, c] = ['A', 'B', 'C'].map((letter) => letter.repeat(40));
const name = 'Developer ID Application: Zoë Möller (TEAM123456)';

test('the signing certificate is found by its whole name, and used by its hash', () => {
  const listed = (...lines: [string, string][]) => lines.map(([hash, title], index) => `  ${index + 1}) ${hash} "${title}"`).join('\n') + `\n     ${lines.length} valid identities found\n`;
  const others: [string, string][] = [[b, 'Apple Development: Zoë Möller (TEAM123456)'], [c, name + ' 2']];
  assert.equal(identityHash(listed(...others, [a, name]), name), a);
  assert.equal(identityHash(listed([a, name.normalize('NFD')]), name), a, 'however the letters are composed');
  assert.equal(identityHash(listed([a, name], [a, name]), name), a, 'the same certificate in two keychains');
  assert.throws(() => identityHash(listed([a, name], [b, name]), name), /2 certificates/);
  assert.throws(() => identityHash(listed(...others), name), /No valid identity/);
  assert.throws(() => identityHash('     0 valid identities found\n', name), /No valid identity/);
});

test('the native app is not signed for a tag that would be published', () => {
  for (const tag of ['v1.1.0', 'v1.1.0-beta.8']) assert.throws(() => refusePublished({ GITHUB_REF_NAME: tag }), /bridging release is missing.*handover\.mjs/);
  for (const tag of ['v1.1.0-test.1', undefined]) refusePublished({ GITHUB_REF_NAME: tag });
});
