import assert from 'node:assert/strict';
import { test } from 'node:test';
import { excerpt, sourceTitle, textChoices, textMenuChoices } from '../src/source-items';
import { obsidian } from '../src/dialects/obsidian';
import { projectSchema } from '../src/project';
import { sourceFileName } from '../src/source-locations';

const summary = (texts: Record<string, string | { path: string; linked: true }>) => ({ project: { texts } }) as unknown as Parameters<typeof textChoices>[0];

test('a created text is named by its readable name, without the storage ID', () => {
  assert.equal(sourceFileName('texts/tx-e33c351e-44e-1: Towards Kegety.md'), '1: Towards Kegety.md');
  assert.deepEqual(textChoices(summary({ 'tx-e33c351e-44e': 'texts/tx-e33c351e-44e-Towards Kegety.md' })),
    [['tx-e33c351e-44e', 'Towards Kegety.md']]);
});
test('linked texts keep their own file name', () => {
  assert.deepEqual(textChoices(summary({ a: { path: '/Users/me/Notes/Day 1.md', linked: true } })), [['a', 'Day 1.md']]);
});
test('texts that share a name are told apart by folder, else by a number', () => {
  assert.deepEqual(textChoices(summary({ a: { path: '/x/Kyrgyzstan/Intro.md', linked: true }, b: { path: '/x/Alps/Intro.md', linked: true } })),
    [['a', 'Intro.md — Kyrgyzstan'], ['b', 'Intro.md — Alps']]);
  assert.deepEqual(textChoices(summary({ 'tx-000000000001': 'texts/tx-000000000001-Intro.md', 'tx-000000000002': 'texts/tx-000000000002-Intro.md' })),
    [['tx-000000000001', 'Intro.md'], ['tx-000000000002', 'Intro.md (2)']]);
});

test('the text box menu names texts by heading and date, not by file name (F-043)', () => {
  const project = projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [],
    texts: { a: 'texts/tx-aaaaaaaa-aaa-Bishkek.md', b: 'notes/Bishkek.md', c: 'texts/tx-cccccccc-ccc-Plain.md', d: 'texts/tx-dddddddd-ddd-Gone.md' } });
  const texts = {
    a: '---\ntitle: "Nachtflug nach Bishkek"\ndate: 2026-08-15\n---\n\nText.',
    b: '# Bishkek\n\nBack in town.',
    c: 'Just a paragraph.',
  };
  assert.deepEqual(textMenuChoices({ project, texts }).map(({ title }) => title),
    ['Nachtflug nach Bishkek · 15 Aug', 'Bishkek', 'Plain.md', 'Gone.md']);
  assert.equal(textMenuChoices({ project, texts })[0].file, 'Bishkek.md — texts');
});

test('a text is named by its heading or header title wherever it is named, else by its file', () => {
  const book = { project: { texts: { a: { path: '/v/03.11.md', linked: true }, b: { path: '/v/Notes.md', linked: true }, c: 'texts/tx-000000000003-Gone.md' } },
    texts: { a: '---\ntitle: Odeceixe – Monchique\n---\nText.', b: 'Just text.' } } as unknown as Parameters<typeof sourceTitle>[0];
  assert.equal(sourceTitle(book, 'text', 'a'), 'Odeceixe – Monchique');
  assert.equal(sourceTitle(book, 'text', 'b'), 'Notes.md');
  assert.equal(sourceTitle(book, 'text', 'c'), 'Gone.md');
});
