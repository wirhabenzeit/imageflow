import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import type { TestContext } from 'node:test';
import { checkedOutput } from './mcp-output-check';
import { AssetFacts } from '../desktop/asset-facts';
import { AuthoringError, createAuthoringService } from '../desktop/authoring-service';
import { checkProject } from '../desktop/check';
import { loadProject } from '../desktop/project';
import { ProjectSession } from '../desktop/project-session';
import { sameBook } from '../desktop/revisions';
import { approveSource, configureSourceAccess } from '../desktop/source-access';
import { configureSourceStore, SourceStore } from '../desktop/source-store';
import type { AuthoringCheckResult } from '../src/authoring-check';
import type { RenderStatus } from '../src/desktop';
import { mm } from '../src/format';
import './persistence-root';

// #414: a linked text that another app saves every few seconds (Obsidian while someone types) changes what the book
// shows, not the book. Checks of the book and commands that do not write the text go on meanwhile.

const status: Extract<RenderStatus, { state: 'ready' }> = {
  state: 'ready', pages: 2, units: [], errors: [], warnings: [], flow: {}, anchors: [],
  template: {
    version: '1', parameters: {}, spreads: { main: { label: 'Main', span: 'spread', parameters: {}, boxes: {}, elements: {} } },
    formatId: 'default', formats: { default: 'Default' },
    format: {
      label: 'Linked text test', trim: { width: mm(100), height: mm(100) },
      bleed: { top: mm(0), bottom: mm(0), outside: mm(0), binding: mm(0) },
      safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
      structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 20, step: 2 } },
      output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
    },
  },
};

async function fixture(t: TestContext) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-linked-text-')));
  const folder = join(work, 'book');
  const cache = join(work, 'cache');
  const text = join(work, 'vault', 'story.md');
  t.after(async () => {
    await SourceStore.drain();
    await AssetFacts.release(folder);
    await SourceStore.drain();
    await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 });
  });
  configureSourceStore(join(work, 'source-cache'));
  configureSourceAccess(join(work, 'source-access'));
  await Promise.all([mkdir(join(folder, 'template'), { recursive: true }), mkdir(cache), mkdir(join(work, 'vault'))]);
  const project = { schemaVersion: 1, title: 'Linked text book', template: { id: 'test', version: '1' },
    spreads: [{ id: 'one', definition: 'main' }], texts: { story: { path: text, linked: true } } };
  await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  await writeFile(join(folder, 'photos.json'), '{}');
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};');
  await writeFile(text, '# Story\n\nFirst words.');
  await approveSource(folder, { key: 'markdown:story', kind: 'markdown', path: text, linked: true });
  const session = new ProjectSession(await loadProject(folder, cache, false));
  t.after(() => session.close());
  let typed = 0;
  // A save of the note in its app, as the watcher of linked sources reports it.
  const type = async () => {
    await writeFile(text, '# Story\n\nTyped ' + ++typed + ' times.');
    session.inputs.invalidate('@markdown/story');
  };
  const hooks: Parameters<typeof createAuthoringService>[0] = {
    session: () => session, cache, docs: resolve('docs'),
    check: (book, request, signal, index, draft) => checkProject(book, cache, request, async () => ({ status }), signal, index, undefined, draft),
    changed: () => {},
    recovery: (message) => assert.fail('Unexpected save recovery: ' + message),
    import: async () => assert.fail('No sources are imported.'),
  };
  const service = createAuthoringService(hooks);
  const call = (name: string, args: Record<string, unknown> = {}) =>
    service(name, { project: session.handle, ...args }, new AbortController().signal).then((result) => checkedOutput(name, result));
  const revision = async () => ((await call('list_books')).projects as { revision: string }[])[0].revision;
  return { folder, cache, session, hooks, call, revision, type };
}

test('a linked text typed in another app moves the input revision, not the book (#414)', async (t) => {
  const { folder, session, type } = await fixture(t);
  const first = await session.inputs.capture();
  assert.ok(session.book.texts.story.includes('First words'), 'the linked text is read');
  const started = Date.now();
  await type();
  const typed = await session.inputs.capture();
  assert.notEqual(typed.revision, first.revision, 'what the book shows changed');
  assert.notEqual(typed.observation, first.observation);
  assert.equal(typed.book, first.book, 'the book did not');
  assert.equal(typed.ownObservation, first.ownObservation);
  assert.equal(typed.files, first.files, 'a loaded book holds the text as it read it');
  assert.ok(sameBook(first.revision, typed.revision));
  // A call that gives up names the text, not the book folder.
  assert.deepEqual(session.inputs.changedSince(started), ['@markdown/story']);
  // A save of the book itself is a new book.
  const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  await writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, title: 'Renamed' }));
  session.inputs.invalidate('project.json');
  const saved = await session.inputs.capture();
  assert.notEqual(saved.book, first.book);
  assert.equal(sameBook(first.revision, saved.revision), false);
  assert.equal(sameBook(first.revision, undefined), false);
});

test('checks and commands go on while a linked text is typed in another app (#414)', async (t) => {
  const { folder, cache, session, hooks, call, revision, type } = await fixture(t);
  let renders = 0;
  // The note is saved during every render, as an app that autosaves every few seconds does during a slow one.
  hooks.check = (book, request, signal, index, draft) => checkProject(book, cache, request, async () => {
    renders++;
    await type();
    return { status };
  }, signal, index, undefined, draft);
  const before = await revision();
  const checked = await call('check_book', { expectedRevision: before }) as AuthoringCheckResult;
  assert.equal(checked.state, 'ready', JSON.stringify(checked.diagnostics));
  assert.equal(renders, 1, 'nothing is checked again');
  assert.equal(checked.revision, before);
  assert.deepEqual(checked.superseded, { revision: await revision() });
  const summary = await call('inspect_book', { view: 'summary' });
  assert.equal(summary.title, 'Linked text book');
  // A command planned at an earlier revision of the book is saved: only the text moved since.
  const committed = await call('apply_book_changes', { expectedRevision: before, idempotencyKey: 'title', label: 'Title',
    operations: [{ op: 'set_title', title: 'Saved while typing' }] });
  assert.equal(committed.committed, true, JSON.stringify(committed));
  assert.equal(JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')).title, 'Saved while typing');
  assert.equal(session.book.project.title, 'Saved while typing');
  // The book moved on with that save: the revision before it is a conflict, as ever.
  await assert.rejects(call('apply_book_changes', { expectedRevision: before, idempotencyKey: 'stale', label: 'Stale',
    operations: [{ op: 'set_title', title: 'Must not save' }] }), (error) => error instanceof AuthoringError && error.code === 'REVISION_CONFLICT');
  // A dry run planned at a revision whose text alone moved says nothing moved.
  const current = await revision();
  await type();
  const dry = await call('apply_book_changes', { expectedRevision: current, idempotencyKey: 'dry', label: 'Dry', dryRun: true,
    operations: [{ op: 'set_title', title: 'Planned' }] });
  assert.equal(dry.revisionMoved, undefined);
  assert.equal(dry.notice, undefined);
  // A draft too, unless its preview is by page number: the text's flow may have moved that page.
  const planned = await revision();
  await type();
  const drafted = await call('check_book', { expectedRevision: planned, draft: { operations: [{ op: 'set_title', title: 'Drafted' }] },
    inspect: { spread: 'one' } }) as AuthoringCheckResult;
  assert.equal(drafted.draft?.applied, true, JSON.stringify(drafted.diagnostics));
  assert.equal((drafted as { revisionMoved?: unknown }).revisionMoved, undefined);
  const paged = await revision();
  await type();
  await assert.rejects(call('check_book', { expectedRevision: paged, draft: { operations: [{ op: 'set_title', title: 'Drafted' }] },
    preview: { target: { page: 1 } } }), (error) => error instanceof AuthoringError && error.code === 'REVISION_CONFLICT');
});

test('a text typed in while a book is inspected does not fail the inspection (#414)', async (t) => {
  const { session, hooks, call, type } = await fixture(t);
  // The note is saved at every capture once the check is done: between the inspection's look before and after it.
  const check = hooks.check;
  let checked = false;
  hooks.check = async (...args) => { const result = await check(...args); checked = true; return result; };
  const capture = session.inputs.capture.bind(session.inputs);
  session.inputs.capture = async (options) => { if (checked) await type(); return capture(options); };
  for (const view of ['summary', 'sources']) {
    checked = false;
    const read = await call('inspect_book', { view });
    assert.equal(read.title, 'Linked text book', view);
  }
  checked = false;
  const context = await call('get_authoring_context');
  assert.ok(context.template, 'the context has the declarations');
});

test('a draft previewed by page number is made from the exact revision (#414)', async (t) => {
  const { cache, hooks, call, revision, type } = await fixture(t);
  // The note is saved while the saved book is checked for the draft: the check of that book stands for the revision,
  // but the draft would be made from the text after it, and pages follow the text.
  let renders = 0;
  hooks.check = (book, request, signal, index, draft) => checkProject(book, cache, request, async () => {
    if (renders++ === 0) await type();
    return { status };
  }, signal, index, undefined, draft);
  const expectedRevision = await revision();
  await assert.rejects(call('check_book', { expectedRevision, draft: { operations: [{ op: 'set_title', title: 'Drafted' }] },
    preview: { target: { page: 1 } } }), (error) => error instanceof AuthoringError && error.code === 'REVISION_CONFLICT');
  // By spread, the same draft goes on.
  renders = 0;
  const spread = await revision();
  const drafted = await call('check_book', { expectedRevision: spread, draft: { operations: [{ op: 'set_title', title: 'Drafted' }] },
    inspect: { spread: 'one' } }) as AuthoringCheckResult;
  assert.equal(drafted.draft?.applied, true, JSON.stringify(drafted.diagnostics));
});
