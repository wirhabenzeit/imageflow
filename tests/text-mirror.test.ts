import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mirrorExtension, mirrorPath } from '../src/mirror';

test('mirror files are named by a plain source ID and extension only', () => {
  assert.equal(mirrorPath('markdown:tx-12ab', '.md'), 'mirror/texts/tx-12ab.md');
  assert.equal(mirrorPath('file:fl-1', ''), 'mirror/files/fl-1');
  for (const key of ['photo:a', 'markdown:../x', 'markdown:a/b', 'markdown:.hidden', 'markdown:', 'file:a.']) assert.equal(mirrorPath(key, '.md'), undefined, key);
  assert.equal(mirrorPath('file:a', '.tar.gz'), undefined);
  assert.equal(mirrorExtension('markdown', '/Vault/Day.MD'), '.md');
  assert.equal(mirrorExtension('file', '/Routes/Day 1.GPX'), '.gpx');
  assert.equal(mirrorExtension('file', '/Routes/README'), '');
  assert.equal(mirrorExtension('file', '/Routes/odd.ex t'), undefined);
});
