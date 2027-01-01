import assert from 'node:assert/strict';
import { test } from 'node:test';
import { networkPendingSuggestion, pendingNetwork, pictureFailureSuggestion } from '../src/network-access';

test('declared origins the book may not reach are reported as waiting for permission', () => {
  assert.deepEqual(pendingNetwork(['https://a.example.com', 'https://b.example.com'], ['https://a.example.com']), ['https://b.example.com']);
  assert.deepEqual(pendingNetwork(['https://a.example.com'], undefined), [], 'no report when the app did not decide the origins');
  assert.deepEqual(pendingNetwork(undefined, []), []);
  assert.match(networkPendingSuggestion(['https://b.example.com']), /Allow/);
});

test('a failed picture mentions permission only while it can be the cause', () => {
  const declared = ['https://tiles.example.com'];
  const failed = { timedOut: false }, slow = { timedOut: true };
  assert.match(pictureFailureSuggestion(failed, { declared, allowed: [] }), /permission/, 'a site still waiting for the user');
  assert.match(pictureFailureSuggestion(failed, { declared, allowed: undefined }), /allowed/, 'the app did not say what is allowed');
  const allowed = pictureFailureSuggestion(failed, { declared, allowed: declared, online: true });
  assert.doesNotMatch(allowed, /allowed|permission/, 'every site allowed: an HTTP 503 is the site\'s, not a permission');
  assert.match(allowed, /try again later/);
  assert.match(pictureFailureSuggestion(slow, { declared, allowed: declared }), /temporary.*internet connection/);
  assert.match(pictureFailureSuggestion(failed, { declared, allowed: declared, online: false }), /offline/);
  assert.doesNotMatch(pictureFailureSuggestion(failed, {}), /allowed|permission/, 'a template without network sites');
});
