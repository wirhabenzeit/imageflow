import assert from 'node:assert/strict';
import test from 'node:test';
import { bookFormatOf, projectSchema } from '../src/project';
import { relocatedReference, sourceLinked, sourcePath, textDialectId, withTextDialect } from '../src/source-locations';
import { computeBookStateRevision } from '../src/book-revision';
import { mergeBookStates } from '../src/sync-merge';
import { portableManifests, projectManifests } from '../src/sync-snapshot';
import { textDialect } from '../src/dialects';
import { textsAt } from '../desktop/project-session';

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

test('setting a dialect keeps the file and the link, and plain Markdown in the book is a path again', () => {
  assert.deepEqual(withTextDialect('texts/a.md', 'obsidian'), { path: 'texts/a.md', dialect: 'obsidian' });
  assert.equal(withTextDialect({ path: 'texts/a.md', dialect: 'obsidian' }, undefined), 'texts/a.md');
  assert.deepEqual(withTextDialect({ path: '/Vault/b.md', linked: true }, 'obsidian'), { path: '/Vault/b.md', linked: true, dialect: 'obsidian' });
  assert.deepEqual(withTextDialect({ path: '/Vault/b.md', linked: true, dialect: 'obsidian' }, undefined), { path: '/Vault/b.md', linked: true });
  assert.equal(textDialectId({ path: 'texts/a.md', dialect: '' }), undefined);
  assert.equal(textDialectId('texts/a.md'), undefined);
});

test('a text keeps its dialect when its file is located elsewhere or copied into the book', () => {
  const linked = { path: '/Vault/Old.md', linked: true, dialect: 'obsidian' };
  assert.deepEqual(relocatedReference(linked, '/Vault/New.md', true), { path: '/Vault/New.md', linked: true, dialect: 'obsidian' });
  assert.deepEqual(relocatedReference(linked, 'texts/tx-1-New.md', false), { path: 'texts/tx-1-New.md', dialect: 'obsidian' });
  assert.equal(relocatedReference({ path: '/Notes/Plain.md', linked: true }, 'texts/tx-2-Plain.md', false), 'texts/tx-2-Plain.md');
  assert.deepEqual(relocatedReference('files/fl-1-Route.gpx', '/Tracks/Route.gpx', true), { path: '/Tracks/Route.gpx', linked: true });
});

test('the dialect counts in the book-state revision, a linked text\'s path does not', async () => {
  const revision = (texts: Record<string, unknown>) => computeBookStateRevision({ project: book(texts), photos: {}, contentDigests: {} });
  const here = await revision({ b: { path: '/Users/a/Vault/b.md', linked: true, dialect: 'obsidian' } });
  assert.equal(await revision({ b: { path: '/Users/b/Notes/b.md', linked: true, dialect: 'obsidian' } }), here);
  assert.notEqual(await revision({ b: { path: '/Users/a/Vault/b.md', linked: true } }), here);
});

test('a dialect set on one Mac reaches another, which keeps its own path to the linked text', () => {
  const base = { project: { ...book({ b: { path: 'b.md', linked: true } }) } as Record<string, unknown>, photos: {}, content: {} };
  const local = structuredClone(base);
  const remote = structuredClone(base);
  (remote.project.texts as Record<string, unknown>).b = { path: 'b.md', linked: true, dialect: 'obsidian' };
  const merged = mergeBookStates({ base, local, remote });
  assert.ok(merged.ok);
  assert.equal(merged.conflicts.length, 0);
  assert.deepEqual((merged.project.texts as Record<string, unknown>).b, { path: 'b.md', linked: true, dialect: 'obsidian' });

  // A snapshot carries the dialect and the file's name, never the folder; a pull keeps this Mac's own path.
  const shared = portableManifests(book({ b: { path: '/Users/a/Vault/b.md', linked: true, dialect: 'obsidian' } }), {});
  assert.deepEqual((shared.project.texts as Record<string, unknown>).b, { path: 'b.md', linked: true, dialect: 'obsidian' });
  const pulled = projectManifests({ project: shared.project, photos: shared.photos }, { project: book({ b: { path: '/Users/b/Notes/b.md', linked: true } }), photos: {} });
  assert.deepEqual((pulled.project as { texts: Record<string, unknown> }).texts.b, { path: '/Users/b/Notes/b.md', linked: true, dialect: 'obsidian' });
});

test('Undo takes a text back to the dialect it had, and leaves it where it is now', () => {
  const then = book({ a: { path: '/Vault/Old.md', linked: true }, b: { path: 'texts/b.md', dialect: 'obsidian' }, gone: 'texts/gone.md' }).texts;
  const now = book({ a: { path: '/Vault/New.md', linked: true, dialect: 'obsidian' }, b: 'texts/b.md', later: 'texts/later.md' }).texts;
  assert.deepEqual(textsAt(then, now), {
    a: { path: '/Vault/New.md', linked: true }, b: { path: 'texts/b.md', dialect: 'obsidian' },
    // Membership is replayed by the caller: a text of either state is kept here.
    gone: 'texts/gone.md', later: 'texts/later.md' });
});
