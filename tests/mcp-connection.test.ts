import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseMcpArguments } from '../src/mcp-contract';
const hash = 'a'.repeat(64);

test('tool contracts require revisions for page numbers and restrict source paths to explicit project folders', () => {
  assert.throws(() => parseMcpArguments('check_book', { project: 'book', preview: { target: { page: 2 } } }), /revision/);
  assert.throws(() => parseMcpArguments('get_authoring_context', { project: 'book', includeSource: ['project.json'] }), /relative to the book folder/);
  assert.throws(() => parseMcpArguments('import_sources', {
    project: 'book', expectedRevision: hash, idempotencyKey: 'file', kind: 'file', paths: ['inbox/file.gpx'],
  }), /accept/);
  assert.equal(parseMcpArguments('check_book', {
    project: 'book', expectedRevision: hash, preview: { target: { page: 2 } },
  }).args.expectedRevision, hash);
});
