import assert from 'node:assert/strict';
import test from 'node:test';
import { bookFormatOf, projectSchema } from '../src/project';
import { sourceLinked, sourcePath, textDialectId } from '../src/source-locations';
import { textDialect } from '../src/dialects';

const book = (texts: Record<string, unknown>) => projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [], texts });

test('a text reference may name a dialect, linked or in the book, and such a book is format 6', () => {
  const plain = book({ a: 'texts/a.md', b: { path: '/Vault/b.md', linked: true } });
  assert.equal(plain.schemaVersion, 1);
  const written = book({ a: { path: 'texts/a.md', dialect: 'obsidian' }, b: { path: '/Vault/b.md', linked: true, dialect: 'obsidian' }, c: 'texts/c.md' });
  assert.equal(written.schemaVersion, 6);
  assert.equal(bookFormatOf(written), 6);
  assert.equal(textDialect(written.texts, 'a')?.id, 'obsidian');
  assert.equal(textDialect(written.texts, 'b')?.id, 'obsidian');
  assert.equal(textDialect(written.texts, 'c'), undefined);
  // A text in the book is still one, in either form.
  assert.equal(sourceLinked(written.texts.a), false);
  assert.equal(sourcePath(written.texts.a), 'texts/a.md');
  assert.equal(sourceLinked(written.texts.b), true);
  // A file parameter has no dialect: its reference is a path or a link.
  assert.throws(() => projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [], files: { f: { path: 'files/f.gpx', dialect: 'obsidian' } } }));
});
