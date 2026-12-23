import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createHash } from 'node:crypto';
import { configureSourceStore, SourceStore } from '../desktop/source-store';
import { configureSourceAccess } from '../desktop/source-access';
import { importIntoProject, loadProject } from '../desktop/project';
import { collectSources, relocateSource, saveDocumentCopy } from '../desktop/source-actions';
import { captureBookStateRevision, captureProjectInputs } from '../desktop/revisions';
import { AssetFacts } from '../desktop/asset-facts';
import { acquireProjectLock, readSaveLedger } from '../desktop/persistence';
import { readMirror, mirrored } from '../desktop/mirror';
import { mirrorExtension, mirrorPath } from '../src/mirror';
import { awayDiagnostics, awayText, sourceWarnings, takeAway } from '../src/away-originals';
import { printProblem, sourceEntries, sourceLinked } from '../src/source-locations';
import type { SourceStatus } from '../src/source-locations';
import { assetMenu } from '../src/asset-menu';
import { foundText } from '../src/export-errors';
import type { ProjectSummary } from '../src/desktop';
import { copyLeanStarter } from './lean-starter';
import './persistence-root';
import { nightly } from './nightly';

// The mirror of linked texts and parameter files in the package (ADR 0015, section 1).

type Hooks = { after: (fn: () => Promise<void>) => void };
async function fixture(t: Hooks, lock = true) {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'if-mirror-')));
  const folder = join(root, 'Book.imageflow');
  t.after(async () => {
    await SourceStore.drain();
    await AssetFacts.release(folder);
    await SourceStore.drain();
    await rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  });
  const external = join(root, 'external');
  const cache = join(root, 'cache');
  await Promise.all([mkdir(external), mkdir(cache)]);
  configureSourceStore(join(root, 'source-cache'));
  configureSourceAccess(join(root, 'source-access'));
  await copyLeanStarter(folder);
  const text = join(external, 'story.md');
  const file = join(external, 'route.gpx');
  await writeFile(text, '# External story\n\nFirst edition.');
  await writeFile(file, '<gpx><trk/></gpx>');
  if (lock) {
    const release = await acquireProjectLock(folder);
    t.after(async () => { await AssetFacts.release(folder); await release(); });
  }
  let book = await loadProject(folder, cache);
  book = (await importIntoProject(book, { kind: 'markdown', mode: 'link' }, [text])).book;
  book = (await importIntoProject(book, { kind: 'file', mode: 'link', accept: ['.gpx'] }, [file])).book;
  const linked = sourceEntries(book).filter((entry) => entry.kind !== 'photo' && entry.linked);
  const textKey = linked.find(({ kind }) => kind === 'markdown')!.key, fileKey = linked.find(({ kind }) => kind === 'file')!.key;
  return { root, folder, external, text, file, cache, book, textKey, fileKey, textId: textKey.slice('markdown:'.length), fileId: fileKey.slice('file:'.length) };
}
const sha = (bytes: Uint8Array | string) => createHash('sha256').update(bytes).digest('hex');
const index = async (folder: string) => JSON.parse(await readFile(join(folder, 'mirror.json'), 'utf8')) as { version: number; sources: Record<string, { digest: string; ext: string; observed: string }> };

test('a linked text and file are mirrored in the package by source ID, outside revisions and the ledger', async (t) => {
  const f = await fixture(t);
  const portable = await captureBookStateRevision(f.folder);
  const local = (await captureProjectInputs(f.folder)).revision;
  const records = (await readSaveLedger(f.folder)).records.length;
  await loadProject(f.folder, f.cache);
  assert.equal(await readFile(join(f.folder, 'mirror/texts', f.textId + '.md'), 'utf8'), '# External story\n\nFirst edition.');
  assert.equal(await readFile(join(f.folder, 'mirror/files', f.fileId + '.gpx'), 'utf8'), '<gpx><trk/></gpx>');
  const mirror = await index(f.folder);
  assert.equal(mirror.version, 1);
  assert.deepEqual(Object.keys(mirror.sources).sort(), [f.fileKey, f.textKey].sort());
  assert.deepEqual({ digest: mirror.sources[f.textKey].digest, ext: mirror.sources[f.textKey].ext }, { digest: sha('# External story\n\nFirst edition.'), ext: '.md' });
  assert.equal(mirror.sources[f.fileKey].ext, '.gpx');
  assert.ok(!Number.isNaN(Date.parse(mirror.sources[f.textKey].observed)));
  // Derived: neither revision moved, nothing was recorded, and no staging file is left.
  assert.equal(await captureBookStateRevision(f.folder), portable);
  assert.equal((await captureProjectInputs(f.folder)).revision, local);
  assert.equal((await readSaveLedger(f.folder)).records.length, records);
  for (const directory of ['', 'mirror/texts', 'mirror/files']) assert.deepEqual((await readdir(join(f.folder, directory))).filter((name) => name.startsWith('.imageflow-write-')), []);
  // An unchanged original writes nothing again.
  const before = await Promise.all(['mirror.json', 'mirror/texts/' + f.textId + '.md'].map((name) => stat(join(f.folder, name), { bigint: true })));
  await loadProject(f.folder, f.cache);
  const after = await Promise.all(['mirror.json', 'mirror/texts/' + f.textId + '.md'].map((name) => stat(join(f.folder, name), { bigint: true })));
  assert.deepEqual(after.map(({ ino, mtimeNs }) => [ino, mtimeNs]), before.map(({ ino, mtimeNs }) => [ino, mtimeNs]));
  // A changed original is mirrored anew, with a later time.
  await writeFile(f.text, '# External story\n\nSecond edition.');
  await loadProject(f.folder, f.cache);
  assert.match(await readFile(join(f.folder, 'mirror/texts', f.textId + '.md'), 'utf8'), /Second edition/);
  assert.equal((await index(f.folder)).sources[f.textKey].digest, sha('# External story\n\nSecond edition.'));
  assert.equal((await index(f.folder)).sources[f.fileKey].observed, mirror.sources[f.fileKey].observed);
});

test('a book whose originals are away shows and prints its texts and files from the mirror, also in a package moved elsewhere', async (t) => {
  const f = await fixture(t);
  await loadProject(f.folder, f.cache);
  await rm(f.text); await rm(f.file);
  // Another Mac, or this one after its caches were cleared: no source cache, no approvals, only the package.
  configureSourceStore(join(f.root, 'other-source-cache'));
  configureSourceAccess(join(f.root, 'other-source-access'));
  const away = await loadProject(f.folder, join(f.root, 'other-cache'), true);
  assert.equal(away.texts[f.textId], '# External story\n\nFirst edition.');
  assert.deepEqual({ text: away.files[f.fileId].text, problem: away.files[f.fileId].problem }, { text: '<gpx><trk/></gpx>', problem: undefined });
  for (const key of [f.textKey, f.fileKey]) {
    const status = away.sources![key];
    assert.notEqual(status.state, 'available');
    assert.deepEqual({ away: status.away, cached: status.cached }, { away: 'mirror', cached: true });
    assert.ok(status.problem && status.mirrored);
    // Print uses the copy: it is the whole source.
    assert.equal(printProblem(status), undefined);
  }
  // Back on a Mac that reads the originals, the book follows them again.
  configureSourceStore(join(f.root, 'source-cache'));
  configureSourceAccess(join(f.root, 'source-access'));
  await writeFile(f.text, '# External story\n\nThird edition.');
  const back = await loadProject(f.folder, f.cache);
  assert.match(back.texts[f.textId], /Third edition/);
  assert.equal(back.sources![f.textKey].away, undefined);
});

test('a mirror file that does not match its digest counts as absent, and a link is never followed', async (t) => {
  const f = await fixture(t);
  await loadProject(f.folder, f.cache);
  const target = join(f.folder, 'mirror/texts', f.textId + '.md');
  await writeFile(target, '# Tampered');
  assert.equal(await mirrored(f.folder, await readMirror(f.folder), f.textKey), undefined);
  // A file elsewhere with the right bytes behind a link is not the book's copy.
  const elsewhere = join(f.root, 'elsewhere.md');
  await writeFile(elsewhere, '# External story\n\nFirst edition.');
  await rm(target); await symlink(elsewhere, target);
  assert.equal(await mirrored(f.folder, await readMirror(f.folder), f.textKey), undefined);
  assert.ok(await mirrored(f.folder, await readMirror(f.folder), f.fileKey));
  // Nor is a mirror folder that is a link written into.
  await rm(join(f.folder, 'mirror'), { recursive: true });
  await rm(join(f.folder, 'mirror.json'));
  const outside = join(f.root, 'outside'); await mkdir(outside);
  await symlink(outside, join(f.folder, 'mirror'));
  await loadProject(f.folder, f.cache);
  assert.deepEqual(await readdir(outside), []);
});

test('the mirror is written only by the book’s writer, never over a newer format, and keeps keys it does not know', async (t) => {
  const reader = await fixture(t, false);
  await loadProject(reader.folder, reader.cache);
  await assert.rejects(stat(join(reader.folder, 'mirror.json')), { code: 'ENOENT' });
  await assert.rejects(stat(join(reader.folder, 'mirror')), { code: 'ENOENT' });

  const f = await fixture(t);
  await loadProject(f.folder, f.cache);
  const written = await index(f.folder);
  await writeFile(join(f.folder, 'mirror.json'), JSON.stringify({ ...written, later: 'kept', sources: { ...written.sources, [f.textKey]: { ...written.sources[f.textKey], omitted: ['embed'] } } }));
  await writeFile(f.file, '<gpx><trk>2</trk></gpx>');
  await loadProject(f.folder, f.cache);
  const kept = JSON.parse(await readFile(join(f.folder, 'mirror.json'), 'utf8'));
  assert.equal(kept.later, 'kept');
  assert.deepEqual(kept.sources[f.textKey].omitted, ['embed']);
  assert.equal(kept.sources[f.fileKey].digest, sha('<gpx><trk>2</trk></gpx>'));
  const newer = JSON.stringify({ version: 2, sources: {}, shape: 'unknown' });
  await writeFile(join(f.folder, 'mirror.json'), newer);
  await writeFile(f.file, '<gpx><trk>3</trk></gpx>');
  await loadProject(f.folder, f.cache);
  assert.equal(await readFile(join(f.folder, 'mirror.json'), 'utf8'), newer);
});

test('a source that is no longer linked loses its mirror, and Copy into Book works from the mirror', nightly, async (t) => {
  const f = await fixture(t);
  await loadProject(f.folder, f.cache);
  await rm(f.text); await rm(f.file);
  configureSourceStore(join(f.root, 'other-source-cache'));
  const away = await loadProject(f.folder, f.cache);
  assert.equal(away.sources![f.textKey].away, 'mirror');
  // Copy into Book of everything linked: the text and the file become the book's own, from their mirrors.
  const collected = await collectSources(away, [f.textKey, f.fileKey]);
  assert.ok(!sourceLinked(collected.project.texts[f.textId]) && !sourceLinked(collected.project.files[f.fileId]));
  assert.equal(collected.texts[f.textId], '# External story\n\nFirst edition.');
  assert.equal(collected.sources![f.textKey].state, 'available');
  assert.equal(collected.files[f.fileId].text, '<gpx><trk/></gpx>');
  const reopened = await loadProject(f.folder, f.cache);
  assert.equal(reopened.texts[f.textId], '# External story\n\nFirst edition.');
  assert.deepEqual((await index(f.folder)).sources, {});
  assert.deepEqual(await readdir(join(f.folder, 'mirror/texts')), []);
  assert.deepEqual(await readdir(join(f.folder, 'mirror/files')), []);
});

test('one text is copied into the book from its mirror, and Save a Copy with all files takes the mirrored ones', nightly, async (t) => {
  const f = await fixture(t);
  await loadProject(f.folder, f.cache);
  await rename(f.text, join(f.external, 'moved'));
  await rm(f.file);
  const away = await loadProject(f.folder, f.cache);
  const copy = join(f.root, 'Copy.imageflow');
  await saveDocumentCopy(away, copy, true);
  const copied = await loadProject(copy, f.cache, true);
  assert.equal(copied.texts[f.textId], '# External story\n\nFirst edition.');
  // Nothing is linked in that copy, so it carries no mirror.
  await assert.rejects(stat(join(copy, 'mirror.json')), { code: 'ENOENT' });
  await assert.rejects(stat(join(copy, 'mirror')), { code: 'ENOENT' });
  assert.ok(!sourceLinked(copied.project.texts[f.textId]) && !sourceLinked(copied.project.files[f.fileId]));
  const owned = await relocateSource(away, f.textKey, undefined, true);
  assert.ok(!sourceLinked(owned.project.texts[f.textId]));
  assert.equal(owned.texts[f.textId], '# External story\n\nFirst edition.');
  // Locating still needs a file that is there.
  await assert.rejects(relocateSource(owned, f.fileKey), /missing|unavailable/i);
});

test('a text the source cache still holds is mirrored when its book is first opened without the original', nightly, async (t) => {
  // A book from before the mirror: read without the writer lock, so nothing was mirrored.
  const f = await fixture(t, false);
  await loadProject(f.folder, f.cache);
  await rm(f.text);
  const release = await acquireProjectLock(f.folder);
  t.after(async () => { await AssetFacts.release(f.folder); await release(); });
  const opened = await loadProject(f.folder, f.cache);
  assert.equal(opened.texts[f.textId], '# External story\n\nFirst edition.');
  assert.equal(opened.sources![f.textKey].away, 'mirror');
  assert.equal(await readFile(join(f.folder, 'mirror/texts', f.textId + '.md'), 'utf8'), '# External story\n\nFirst edition.');
});

test('the book’s copy of an away original stands over an older reading in this Mac’s source cache', nightly, async (t) => {
  const f = await fixture(t);
  await loadProject(f.folder, f.cache);
  // Another Mac read a later edition and mirrored it; the package comes back here, where the original is away and the
  // source cache still holds the first edition.
  const later = '# External story\n\nSecond edition.';
  const before = await index(f.folder);
  await writeFile(join(f.folder, 'mirror/texts', f.textId + '.md'), later);
  await writeFile(join(f.folder, 'mirror.json'), JSON.stringify({ ...before, sources: { ...before.sources, [f.textKey]: { digest: sha(later), ext: '.md', observed: '2030-01-01T00:00:00.000Z' } } }));
  await rm(f.text);
  for (let i = 0; i < 2; i++) {
    const opened = await loadProject(f.folder, f.cache);
    assert.equal(opened.texts[f.textId], later);
    assert.equal(opened.sources![f.textKey].away, 'mirror');
  }
  assert.equal(await readFile(join(f.folder, 'mirror/texts', f.textId + '.md'), 'utf8'), later);
  assert.equal((await index(f.folder)).sources[f.textKey].digest, sha(later));
});

test('mirror files are named by a plain source ID and extension only', () => {
  assert.equal(mirrorPath('markdown:tx-12ab', '.md'), 'mirror/texts/tx-12ab.md');
  assert.equal(mirrorPath('file:fl-1', ''), 'mirror/files/fl-1');
  for (const key of ['photo:a', 'markdown:../x', 'markdown:a/b', 'markdown:.hidden', 'markdown:', 'file:a.']) assert.equal(mirrorPath(key, '.md'), undefined, key);
  assert.equal(mirrorPath('file:a', '.tar.gz'), undefined);
  assert.equal(mirrorExtension('markdown', '/Vault/Day.MD'), '.md');
  assert.equal(mirrorExtension('file', '/Routes/Day 1.GPX'), '.gpx');
  assert.equal(mirrorExtension('file', '/Routes/README'), '');
  assert.equal(mirrorExtension('file', '/Routes/odd.ex t'), undefined);
});

const status = (kind: 'markdown' | 'file', id: string, extra: Partial<SourceStatus> = {}) => ({ kind, id, key: kind + ':' + id, path: '/Vault/' + id + '.md', linked: true, name: id + '.md',
  state: 'missing', problem: 'Original missing: /Vault/' + id + '.md', cached: true, away: 'mirror', mirrored: '2026-12-02T10:00:00.000Z', ...extra }) as unknown as SourceStatus;

test('Book check sums texts and files drawn from their copies into one note, which is no error and marks no page', () => {
  const sources = { 'markdown:a': status('markdown', 'a'), 'markdown:b': status('markdown', 'b', { mirrored: '2026-11-20T10:00:00.000Z' }), 'file:r': status('file', 'r') };
  const warnings = [...sourceWarnings(sources),
    { message: 'Placed', code: 'source-mirrored', spread: 's1', box: 'text', source: 'a', sourceKind: 'markdown' as const, away: 'mirror' as const, details: { mirrored: '2026-12-02T10:00:00.000Z' } }];
  // A file read from its copy is named, though no parameter reports it.
  assert.equal(warnings.filter(({ sourceKind }) => sourceKind === 'file').length, 1);
  const found = takeAway({ errors: [], warnings });
  assert.deepEqual([found.errors, found.warnings], [[], []]);
  assert.equal(found.notes.length, 1);
  assert.deepEqual(found.notes[0].copies, { texts: 2, files: 1, oldest: '2026-11-20T10:00:00.000Z' });
  assert.equal(awayText(found.notes[0]), '2 texts and 1 file are shown and printed from their copies in this book, the oldest read on 20 November 2026. Their originals can’t be read on this Mac now.');
  assert.equal(awayText({ away: 'mirror', sources: ['a'], copies: { texts: 1, files: 0, oldest: '2026-12-02T10:00:00.000Z' } }),
    '1 text is shown and printed from its copy in this book, read on 2 December 2026. Its original can’t be read on this Mac now.');
  const [diagnostic] = awayDiagnostics(found.notes);
  assert.deepEqual({ code: diagnostic.code, severity: diagnostic.severity, places: diagnostic.occurrences?.length }, { code: 'source-mirrored', severity: 'warning', places: 1 });
  // An export's summary counts no page of theirs as printed from a preview.
  assert.doesNotMatch(foundText({ errors: [], warnings }, 'print'), /preview/);
});

test('Copy into Book is offered for a text drawn from its copy, and not for one that is simply missing', async (t) => {
  const f = await fixture(t);
  await loadProject(f.folder, f.cache);
  await rm(f.text);
  const summary = { ...(await loadProject(f.folder, f.cache)) } as unknown as ProjectSummary;
  const copyEnabled = (sources: ProjectSummary['sources']) => assetMenu({ ...summary, sources }, [f.textKey])
    .flatMap((item) => typeof item !== 'string' && 'command' in item && item.command === 'asset-copy' ? [item.enabled] : [])[0];
  assert.equal(copyEnabled(summary.sources), true);
  // Its content is here, so Quick Look reads it; a text that is simply missing has nothing to show.
  const previewEnabled = (sources: ProjectSummary['sources']) => assetMenu({ ...summary, sources }, [f.textKey])
    .flatMap((item) => typeof item !== 'string' && 'command' in item && item.command === 'asset-preview' ? [item.enabled] : [])[0];
  assert.equal(previewEnabled(summary.sources), true);
  assert.equal(previewEnabled({ ...summary.sources, [f.textKey]: { ...summary.sources![f.textKey], away: undefined } }), false);
  assert.equal(copyEnabled({ ...summary.sources, [f.textKey]: { ...summary.sources![f.textKey], away: undefined } }), false);
});
