import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { ProjectSummary } from '../src/desktop';
import { createHostEdits, patchProject } from '../src/host-edits';
import { appAsks } from '../src/page-protocol';
import type { Project } from '../src/project';

const spread = (id: string, title = '') => ({ id, definition: 'one', params: { title }, boxes: {}, elements: {} });
const project = (...spreads: object[]) => ({ title: 'Book', params: {}, spreads }) as unknown as Project;
const summary = (id: string, order: number, book: Project, revision = id) =>
  ({ id, project: book, photos: [], photoRevisions: {}, texts: {}, sources: {}, history: {}, followed: { revision, order } }) as unknown as ProjectSummary;

test('a change is applied to the project, and what it leaves alone stays the same object', () => {
  const book = project(spread('a'), spread('b'), spread('c'));
  const titled = patchProject(book, { spreads: [{ index: 1, id: 'b', state: spread('b', 'New') as any }] })!;
  assert.equal((titled.spreads[1] as any).params.title, 'New');
  assert.equal(titled.spreads[0], book.spreads[0]);
  const ids = (next?: Project) => next?.spreads.map(({ id }) => id).join('');
  assert.equal(ids(patchProject(book, { moved: { id: 'c', from: 2, to: 0 } })), 'cab');
  assert.equal(ids(patchProject(book, { replaced: { start: 1, count: 1, ids: ['d', 'e'] },
    spreads: [{ index: 1, id: 'd', state: spread('d') as any }, { index: 2, id: 'e', state: spread('e') as any }] })), 'adec');
  assert.deepEqual(patchProject(book, { parameters: [{ key: 'accent', value: 'red' }, { sheet: 'a', key: 'x', value: 1 }] })!.params, { accent: 'red' });
  assert.deepEqual(book.params, {});
  assert.equal(patchProject(book, { cover: { definition: 'c' } as any })!.cover!.definition, 'c');
  assert.equal(patchProject(book, { fields: { title: 'Other' } })!.title, 'Other');
});

test('a change that does not fit the book, or brings pictures or a template, asks for the whole book', () => {
  const book = project(spread('a'), spread('b'));
  assert.equal(patchProject(book, { spreads: [{ index: 0, id: 'b', state: spread('b') as any }] }), undefined);
  assert.equal(patchProject(book, { moved: { id: 'a', from: 1, to: 0 } }), undefined);
  assert.equal(patchProject(book, { replaced: { start: 0, count: 0, ids: ['unknown'] } }), undefined);
  assert.equal(patchProject(book, { sources: {} }), undefined);
  assert.equal(patchProject(book, { fields: { format: 'a4' } }), undefined);
});

function connected() {
  const answers: Record<string, (payload: any) => any> = {}, asked: any[] = [];
  let answer: any = { outcome: 'applied' };
  const host = createHostEdits({
    answer: (kind: string, run: any) => { answers[kind] = run; },
    request: async (kind: string, payload: any) => { asked.push([kind, payload]); return answer; },
  } as any, { renderData: async (id) => ({ project: 'of ' + id, media: 'kept' }) as any, requestBookStatus: async () => null, tellStatus: () => undefined });
  const shown: ProjectSummary[] = [];
  host.edits.onChange((next) => { shown.push(next); host.edits.adopted(next); return true; });
  const change = (from: string, to: string, order: number, title: string) =>
    answers.applyChange({ from, to, order, change: JSON.stringify({ spreads: [{ index: 0, id: 'a', state: spread('a', title) }] }), undo: 'Text' });
  return { host, shown, asked, change, refuse: (next: any) => { answer = next; } };
}

test('changes are taken in their order, and the frames draw them with the pictures of the book that was loaded', async () => {
  const { host, shown, change } = connected();
  // The drawing has an id of its own; the app's changes name the book.
  host.edits.adopted(summary('render', 1, project(spread('a')), 'r1'));
  assert.deepEqual(change('r1', 'r2', 2, 'Two'), { taken: true });
  assert.deepEqual(change('r1', 'r3', 3, 'From another state'), { taken: false });
  assert.deepEqual(change('r0', 'r1', 1, 'Old'), { taken: true });
  assert.deepEqual(change('r2', 'r3', 3, 'Three'), { taken: true });
  assert.deepEqual(shown.map(({ id }) => id), ['r2', 'r3']);
  assert.deepEqual(shown[1].history, { undo: 'Text' });
  const drawn = await host.renderData('r3') as any;
  assert.deepEqual([drawn.media, drawn.project.spreads[0].params.title], ['kept', 'Three']);
  assert.ok(host.edits.hasShown('render') && host.edits.hasShown('r2') && !host.edits.hasShown('r9'));
});

test('whole books of the app are taken only when newer than the page, or with another picture', () => {
  const { host, change } = connected();
  host.edits.adopted(summary('r1', 1, project(spread('a'))));
  change('r1', 'r2', 2, 'Two');
  change('r2', 'r3', 3, 'Three');
  const tell = (value: ProjectSummary) => host.changes({ value } as any).length;
  assert.equal(tell(summary('r2', 2, project(spread('a')))), 0);
  assert.equal(tell(summary('r3', 3, project(spread('a')))), 0);
  assert.equal(tell({ ...summary('r3', 3, project(spread('a'))), photoRevisions: { p: 'new' } } as any), 2);
  assert.equal(tell(summary('r4', 4, project(spread('a')))), 1);
  // Its photos in another order are the same photos.
  const photos = (...ids: string[]) => ({ photoRevisions: Object.fromEntries(ids.map((id) => [id, 'key of ' + id])) });
  host.edits.adopted({ ...summary('r5', 5, project(spread('a'))), ...photos('p', 'q') } as any);
  assert.equal(tell({ ...summary('r5', 5, project(spread('a'))), ...photos('q', 'p') } as any), 0);
});

test('a book read again that draws no sheet differently leaves the page as it is', async () => {
  const { host, change } = connected();
  const sources = (state: string) => ({ sources: { 'photo:p': { kind: 'photo', state } } });
  const book = (id: string, order: number, revision: string, state: string, more = {}) =>
    ({ ...summary(id, order, project(spread('a')), revision), ...sources(state), ...more }) as any as ProjectSummary;
  const tell = (value: ProjectSummary, redraw?: string[]) => host.changes({ value, ...(redraw ? { redraw } : {}) }).length;
  host.edits.adopted(book('render', 1, 'r1', 'offline'));
  // Not before the page has drawn it and knows its template.
  assert.equal(tell(book('again', 1, 'r1', 'available'), []), 1);
  await host.renderData('render');
  host.onStatus({ project: 'render', type: 'status', status: { state: 'ready' } });
  assert.equal(tell(book('again', 1, 'r1', 'available')), 1);
  assert.equal(tell(book('again', 1, 'r1', 'available'), ['a']), 1);
  assert.equal(tell(book('again', 1, 'r1', 'available', { photoRevisions: { q: 'new' } }), []), 1);
  assert.equal(tell(book('later', 2, 'r2', 'available'), []), 1);
  assert.equal(tell(book('again', 1, 'r1', 'available'), []), 0);
  // Nor does the edit after it, which the app follows with the sources as they are now.
  change('r1', 'r2', 2, 'Two');
  assert.equal(tell(book('r2', 2, 'r2', 'available')), 0);
  assert.equal((await host.renderData('r2') as any).media, 'kept');
});

test('an edit says the book it was made on, and a refusal has its words and its code', async () => {
  const { host, asked, change, refuse } = connected();
  host.edits.adopted(summary('render', 1, project(spread('a')), 'r1'));
  change('r1', 'r2', 2, 'Two');
  assert.equal((await host.edits.request({ operations: [{ op: 'clear_box' }], label: 'Cleared' })).applied, true);
  assert.deepEqual([asked[0][1].basedOn, asked[0][1].operations, asked[0][1].label], ['r2', '[{"op":"clear_box"}]', 'Cleared']);
  refuse({ outcome: 'refused', code: 'SET_FULL', message: 'Full' });
  await assert.rejects(host.edits.request({ label: 'More' }), { message: 'Full', code: 'SET_FULL' });
});

test('an edit says what it is meant for, and whether it changed the book', async () => {
  const { host, asked, refuse } = connected();
  host.edits.adopted(summary('render', 1, project(spread('a')), 'r1'));
  assert.deepEqual(await host.edits.request({ operations: [{ op: 'turn_photo', spread: 'a', box: 'hero', by: 'left' }], label: 'Turn',
    expects: { sheet: 'a', page: 'left', layout: 'photo', box: { id: 'hero', kind: 'photo', source: 'segla' },
      values: [{ parameter: 'boxes.hero.ratio', value: 0.5 }, { parameter: 'document.accent' }, { photo: 'segla', field: 'caption', value: 'A peak' }] } }), { applied: true });
  const [kind, sent] = asked[0];
  assert.equal(kind, 'requestEdit');
  assert.equal(sent.basedOn, 'r1');
  assert.deepEqual(sent.expects, { sheet: 'a', page: 'left', layout: 'photo', box: { id: 'hero', kind: 'photo', source: 'segla' },
    values: [{ parameter: 'boxes.hero.ratio', value: '0.5' }, { parameter: 'document.accent' }, { photo: 'segla', field: 'caption', value: '"A peak"' }] });
  assert.equal(appAsks.requestEdit.params.safeParse(sent).success, true);

  refuse({ outcome: 'unchanged' });
  assert.deepEqual(await host.edits.request({ operations: [] }), { applied: false });
  assert.equal('expects' in asked[1][1], false);
});

test('a caption goes to the app as what was typed and where, and is answered as an edit', async () => {
  const { host, asked, refuse } = connected();
  host.edits.adopted(summary('render', 1, project(spread('a')), 'r1'));
  const typed = { photo: 'segla', caption: 'A peak', before: '', spread: 'a', page: 'left' as const, layout: 'photo', box: 'hero' };
  assert.deepEqual(await host.edits.caption({ ...typed, label: 'Caption updated' }), { applied: true });
  const [kind, { operationId, ...sent }] = asked[0];
  assert.equal(kind, 'saveCaption');
  assert.deepEqual(sent, { ...typed, label: 'Caption updated' });
  assert.equal(appAsks.saveCaption.params.safeParse({ operationId, ...sent }).success, true);
  refuse({ outcome: 'refused', code: 'PLACE_CHANGED', message: 'Another photo is there now.' });
  await assert.rejects(host.edits.caption(typed), (error: any) => error.code === 'PLACE_CHANGED' && error.message === 'Another photo is there now.');
});
