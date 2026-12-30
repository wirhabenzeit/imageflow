import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseMcpArguments } from '../src/mcp-contract';

test('the check_book contract scopes batch references and revisions to drafts', () => {
  const project = 'handle';
  const expectedRevision = 'a'.repeat(64);
  const draft = { operations: [{ op: 'insert_spread', definition: 'chapter', ref: 'chapter' }] };
  assert.throws(() => parseMcpArguments('check_book', { project, preview: { target: { spread: '$chapter' } } }), /Batch references/);
  assert.throws(() => parseMcpArguments('check_book', { project, draft }), /Draft checks require/);
  assert.throws(() => parseMcpArguments('check_book', { project, expectedRevision, draft: { operations: [] } }));
  const parsed = parseMcpArguments('check_book', { project, expectedRevision, draft, preview: { target: { spread: '$chapter' } } });
  assert.deepEqual((parsed.args.preview as { target: unknown }).target, { spread: '$chapter' });
});

test('a preview target key put beside the target says where it belongs (27 Nov)', () => {
  assert.throws(() => parseMcpArguments('check_book', { project: 'handle', preview: { target: { spreads: ['s1', 's2'] }, columns: 2 } }),
    /preview: "columns" belongs inside preview\.target/);
});
