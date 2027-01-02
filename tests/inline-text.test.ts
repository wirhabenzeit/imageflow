import assert from 'node:assert/strict';
import { test } from 'node:test';
import { plainText, splitParagraphs, textEditorOwner, textFits, textProblem } from '../src/inline-text';
import { convertClosing } from '../src/formatted-text';
import { parseRichValue, serializeRichValue } from '../src/inline-format';
import { readEdit, resolveEditPath } from '../src/editing';
import { p } from '../src/parameters';
import { projectSchema } from '../src/project';
import { capabilities, contract1Capabilities } from '../src/runtime-exports';

test('inline-text is discoverable in the pre-release contract-1 baseline', () => {
  assert.ok(capabilities.includes('inline-text'));
  assert.ok((contract1Capabilities as readonly string[]).includes('inline-text'));
});

test('inline text normalizes paste without truncating invalid drafts', () => {
  assert.equal(plainText('a\r\nb\rc\nd', true), 'a\nb\nc\nd');
  assert.equal(plainText('a\r\nb\rc\nd', false), 'a b c d');
  const field = p.string({ label: 'Heading', default: '', maxLength: 3 });
  assert.equal(textProblem(field, ''), '');
  assert.match(textProblem(field, 'four'), /at most 3 characters.*typing is kept/);
});

test('splitParagraphs and rich paragraph serialization round-trip blank-line separated prose', () => {
  assert.deepEqual(splitParagraphs(''), []);
  assert.deepEqual(splitParagraphs('Single'), ['Single']);
  assert.deepEqual(splitParagraphs('First\n\nSecond'), ['First', 'Second']);
  assert.deepEqual(splitParagraphs('Line 1\nLine 2\r\n\r\nSecond\n \n\nThird\n\n'), ['Line 1\nLine 2', 'Second', 'Third']);
  const rich = parseRichValue('First **bold**\nsoft\n\nSecond *italic*', true);
  assert.equal(serializeRichValue(rich, true, true), 'First **bold**\nsoft\n\nSecond *italic*');
  // Live marker conversion does not match across a paragraph boundary.
  const across = parseRichValue('Start *one\n\ntwo*', true);
  assert.equal(convertClosing(across, across.length), undefined);
});

test('small, transformed and non-opted-in targets use the parameter panel', () => {
  const target = { spread: 'one', edits: ['heading'], occurrence: 0, inlineText: true, x: 0, y: 0, width: 200, height: 30 };
  assert.ok(textFits(target));
  assert.ok(!textFits({ ...target, inlineText: false }));
  assert.ok(!textFits({ ...target, upright: false }));
  // A heading at whole-spread zoom: 48 × 12 screen pixels is enough, a pixel less on either side is not.
  assert.ok(textFits({ ...target, width: 48, height: 12 }));
  assert.ok(!textFits({ ...target, width: 47 }));
  assert.ok(!textFits({ ...target, height: 11 }));
});

test('vertical text needs length along its height and width for one line', () => {
  const target = { spread: 'one', edits: ['heading'], occurrence: 0, inlineText: true, vertical: true, x: 0, y: 0, width: 30, height: 200 };
  assert.ok(textFits(target));
  assert.ok(textFits({ ...target, width: 12, height: 48 }));
  assert.ok(!textFits({ ...target, width: 11 }));
  assert.ok(!textFits({ ...target, height: 40 }));
  // The same rectangle is too narrow for horizontal text.
  assert.ok(!textFits({ ...target, vertical: false }));
});

const field = p.string({ label: 'Heading', default: 'Default', multiline: true, maxLength: 30 });
const template = { parameters: { title: field }, spreads: { title: { parameters: { heading: field },
  boxes: { hero: { parameters: { caption: field } } }, elements: { note: { parameters: { text: field } } } } } };

test('custom editor ownership wins for document, element and owned layout strings, but not unowned box strings', () => {
  const owned = { ...template, editors: { titles: { parameters: ['title'] } }, spreads: { title: {
    ...template.spreads.title, elements: { note: { parameters: { text: field }, editor: { parameters: ['text'], spread: ['heading'] } } },
  } } };
  assert.deepEqual(textEditorOwner(owned, 'title', 'document.title'), { kind: 'document', editor: 'titles' });
  assert.deepEqual(textEditorOwner(owned, 'title', 'elements.note.text'), { kind: 'element', element: 'note' });
  assert.deepEqual(textEditorOwner(owned, 'title', 'heading'), { kind: 'element', element: 'note' });
  assert.equal(textEditorOwner(owned, 'title', 'boxes.hero.caption'), undefined);
  assert.equal(textEditorOwner(owned, 'missing', 'heading'), undefined);
});
