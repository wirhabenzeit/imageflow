import assert from 'node:assert/strict';
import { test } from 'node:test';
import { excerpt, sourceTitle, textChoices, textMenuChoices, words } from '../src/source-items';
import { obsidian } from '../src/dialects/obsidian';
import { projectSchema } from '../src/project';
import { sourceFileName, storedFileName } from '../src/source-locations';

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

test('text tiles leave out the YAML header and name the text by its title (F-030)', () => {
  const day = '---\ntitle: Towards Kegety\ndate: 2026-08-17\nplaces:\n  - Kegety pass\n---\n\nWe left Bishkek early.\n';
  const { heading, body, meta } = excerpt(day);
  assert.equal(heading, 'Towards Kegety');
  assert.equal(body, 'We left Bishkek early.');
  assert.deepEqual(meta, { title: 'Towards Kegety', date: '2026-08-17', places: ['Kegety pass'] });
  assert.equal(words(day), 4);
  assert.equal(excerpt('# Day 1\n---\nRule above').heading, 'Day 1', 'a heading in the text wins, and a rule is not a header');
  assert.equal(excerpt('---\n\n---\nText').body, 'Text');
  // A diary text that starts with prose: its title, not the next day's section heading, names it.
  const diary = excerpt('---\ntitle: Karakol Valley\n---\n\nWe wake up early.\n\n### 20.08. Tyres in Bishkek\n\nAn early start.');
  assert.equal(diary.heading, 'Karakol Valley');
  assert.equal(diary.body, 'We wake up early. 20.08. Tyres in Bishkek An early start.');
  assert.equal(excerpt('We wake up.\n\n## Later').heading, undefined);
});

test('stored file names keep umlauts, also when macOS hands them over decomposed (F-026)', () => {
  const decomposed = '2026-08-22 Söng Kul.gpx';
  assert.equal(storedFileName(decomposed), '2026-08-22 Söng Kul.gpx');
  assert.equal(storedFileName(decomposed).length, '2026-08-22 Söng Kul.gpx'.length, 'composed, as one character');
  assert.equal(storedFileName('Café crème.md'), 'Café crème.md');
  assert.equal(storedFileName('a/b:c?.gpx'), 'a-b-c-.gpx');
  assert.equal(storedFileName('क्षेत्र.md'), 'क्षेत्र.md', 'scripts with marks that do not compose keep them');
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

test('a text from Obsidian counts and shows as it prints: links by their text, without embeds and comments', () => {
  const note = '---\ntitle: Odeceixe – Monchique\n---\n\n> [!tip] Lunch\n> Fish in [[Monchique|town]] ==twice== %%check the price%% then ![[IMG_1.jpg]] [[Sagres#Cape]].\n';
  assert.equal(excerpt(note, obsidian).body, 'Lunch Fish in town twice then Sagres > Cape.');
  assert.equal(words(note, obsidian), 8);
  assert.equal(excerpt('A == b and [[Sagres#Cape| ]].', obsidian).body, 'A == b and Sagres > Cape.');
  // As plain Markdown, which is what a text without a dialect is, the markers count as words do.
  assert.equal(words('To [[Sagres|the cape]] %%check the price%%.'), 6);
});

test('a text is named by its heading or header title wherever it is named, else by its file', () => {
  const book = { project: { texts: { a: { path: '/v/03.11.md', linked: true }, b: { path: '/v/Notes.md', linked: true }, c: 'texts/tx-000000000003-Gone.md' } },
    texts: { a: '---\ntitle: Odeceixe – Monchique\n---\nText.', b: 'Just text.' } } as unknown as Parameters<typeof sourceTitle>[0];
  assert.equal(sourceTitle(book, 'text', 'a'), 'Odeceixe – Monchique');
  assert.equal(sourceTitle(book, 'text', 'b'), 'Notes.md');
  assert.equal(sourceTitle(book, 'text', 'c'), 'Gone.md');
});
