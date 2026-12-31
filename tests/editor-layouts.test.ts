import assert from 'node:assert/strict';
import { test } from 'node:test';
import { editorLayoutsAt, firstEditorLayouts } from '../src/editing';
import type { Layouts } from '../src/layouts';
import { mm, printFormat } from '../src/format';

const format = printFormat({ label: 'Book', trim: { width: mm(100), height: mm(100) }, bleed: mm(3), safe: mm(5),
  ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } });
const layout = (sides?: ('left' | 'right')[]) => ({ label: 'Page', span: 'page' as const, sides, parameters: {}, boxes: {}, elements: {} });
const pages: Layouts = { any: layout(), left: layout(['left']), right: layout(['right']) };

test('a new sheet is offered the page layouts whose side fits where it goes', () => {
  assert.deepEqual(firstEditorLayouts(pages, format), ['any', 'left', 'right']);
  const ends = { ...format, structure: { ...format.structure, ends: 'single-pages' as const } };
  assert.deepEqual(firstEditorLayouts(pages, ends), ['any', 'right']);
  assert.deepEqual(editorLayoutsAt(pages, ends, { index: 2, count: 3 }), ['any', 'left']);
});
