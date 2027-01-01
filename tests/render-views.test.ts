import assert from 'node:assert/strict';
import { test } from 'node:test';
import { pageView } from '../src/render-views';

const view = (query: string, mode: 'edit' | 'export') => () => pageView(new URLSearchParams(query), mode);

test('a render page draws the view its address names, and refuses one that is missing, unknown or for another book', () => {
  assert.equal(view('view=sheet&spread=one', 'edit')(), 'sheet');
  assert.equal(view('view=print', 'export')(), 'print');
  assert.equal(view('view=cover', 'edit')(), 'cover');
  assert.equal(view('view=cover', 'export')(), 'cover');
  assert.throws(view('', 'export'), /names no view/);
  assert.throws(view('view=thumbs', 'edit'), /no view thumbs/);
  assert.throws(view('view=toString', 'edit'), /no view toString/);
  assert.throws(view('view=print', 'edit'), /not for a book in mode edit/);
  assert.throws(view('view=sheet', 'export'), /not for a book in mode export/);
});
