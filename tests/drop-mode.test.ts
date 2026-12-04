import assert from 'node:assert/strict';
import test from 'node:test';
import { dropModeText } from '../src/drop-mode';
import { optionDropMode } from '../src/source-locations';

test('a drop of files says whether it links or copies, and what Option changes', () => {
  assert.equal(dropModeText({ mode: 'copy', policy: 'copy', count: 3 }), 'Copy 3 files into the book · hold ⌥ to link');
  assert.equal(dropModeText({ mode: 'link', policy: 'copy', count: 1 }), 'Link 1 file · release ⌥ to copy');
  assert.equal(dropModeText({ mode: 'link', policy: 'link', count: 0 }), 'Link files · hold ⌥ to copy');
  assert.equal(dropModeText({ mode: 'copy', policy: 'link', count: 2 }), 'Copy 2 files into the book · release ⌥ to link');
  // The drop does what the label said: Option asks for the other mode, and without it the book's policy decides.
  assert.equal(optionDropMode({ altKey: false }, 'link'), undefined);
  assert.equal(optionDropMode({ altKey: true }, 'link'), 'copy');
  assert.equal(optionDropMode({ altKey: true }, undefined), 'link');
});
