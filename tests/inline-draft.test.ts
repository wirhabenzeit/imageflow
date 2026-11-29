import assert from 'node:assert/strict';
import { test } from 'node:test';
import { backUpInlineDraft, forgetInlineDraft, inlineDraftField, recoverableInlineDraft } from '../src/inline-draft';

const memory = () => {
  const items = new Map<string, string>();
  return { getItem: (key: string) => items.get(key) ?? null, setItem: (key: string, value: string) => { items.set(key, value); } };
};
const field = inlineDraftField('book', 'spread', undefined, 'heading');

test('typing left unsaved by one session is offered to the next, and a save clears it', () => {
  const store = memory();
  backUpInlineDraft(field, { session: 'a', text: 'Long typed text', before: 'Saved', at: 1 }, store, 2);
  // Not to the session that typed it, and not when the field already says the same.
  assert.equal(recoverableInlineDraft(field, 'a', 'Saved', store, 3), undefined);
  assert.equal(recoverableInlineDraft(field, 'b', 'Long typed text', store, 3), undefined);
  assert.equal(recoverableInlineDraft(field, 'b', 'Saved', store, 3)?.text, 'Long typed text');
  // Typing in the new session keeps the earlier draft on offer.
  backUpInlineDraft(field, { session: 'b', text: 'Other', before: 'Saved', at: 4 }, store, 5);
  assert.equal(recoverableInlineDraft(field, 'b', 'Saved', store, 6)?.text, 'Long typed text');
  assert.equal(recoverableInlineDraft(field, 'c', 'Saved', store, 6)?.text, 'Other');
  forgetInlineDraft(field, undefined, store, 7);
  assert.equal(recoverableInlineDraft(field, 'c', 'Saved', store, 8), undefined);
});

test('typing back to the saved text, dismissing and age remove a draft', () => {
  const store = memory();
  backUpInlineDraft(field, { session: 'a', text: 'Changed', before: 'Saved', at: 1 }, store, 1);
  backUpInlineDraft(field, { session: 'a', text: 'Saved', before: 'Saved', at: 2 }, store, 2);
  assert.equal(recoverableInlineDraft(field, 'b', 'Saved', store, 3), undefined);
  backUpInlineDraft(field, { session: 'a', text: 'Changed', before: 'Saved', at: 4 }, store, 4);
  forgetInlineDraft(field, 'a', store, 5);
  assert.equal(recoverableInlineDraft(field, 'b', 'Saved', store, 6), undefined);
  backUpInlineDraft(field, { session: 'a', text: 'Old', before: 'Saved', at: 0 }, store, 0);
  assert.equal(recoverableInlineDraft(field, 'b', 'Saved', store, 31 * 24 * 60 * 60 * 1000), undefined);
});

test('fields and captions are kept apart, and unusable storage loses nothing but the backup', () => {
  const store = memory();
  const caption = inlineDraftField('book', 'spread', undefined, 'caption', 'hero');
  assert.notEqual(caption, inlineDraftField('book', 'spread', undefined, 'caption'));
  assert.notEqual(field, inlineDraftField('book', 'spread', 'left', 'heading'));
  backUpInlineDraft(caption, { session: 'a', text: 'A caption', before: '', at: 1 }, store, 1);
  assert.equal(recoverableInlineDraft(field, 'b', '', store, 2), undefined);
  store.setItem('imageflow.inline-text-drafts', 'not json');
  assert.equal(recoverableInlineDraft(caption, 'b', '', store, 2), undefined);
  const broken = { getItem: () => { throw new Error('denied'); }, setItem: () => { throw new Error('denied'); } };
  assert.doesNotThrow(() => backUpInlineDraft(field, { session: 'a', text: 'x', before: '', at: 1 }, broken));
  assert.equal(recoverableInlineDraft(field, 'b', '', broken), undefined);
});
