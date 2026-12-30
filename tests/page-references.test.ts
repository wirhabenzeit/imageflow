import assert from 'node:assert/strict';
import { test } from 'node:test';
import { assetUsage, clearFileAssignments, fileAssigned } from '../src/asset-usage';
import { sourceUsage } from '../src/editing';
import { keptOutside } from '../src/layouts';
import type { Layouts } from '../src/layouts';
import { projectSchema, storedBoxes, storedStates } from '../src/project';
import type { Project, SpreadState } from '../src/project';

// Phase 2 of ADR 0009: every code path that reads or rewrites references reads every state a spread stores. These
// books reference their photos, texts and files only from page states, page parameters and replaced content.

const paged = (ids: { photo: string; text: string; file: string; replaced: string }): Pick<SpreadState, 'pages' | 'displaced'> => ({
  pages: {
    left: { definition: 'photoPage', params: { track: ids.file }, boxes: { hero: { photo: ids.photo, params: {} } }, elements: {} },
    right: { params: {}, boxes: { story: { text: ids.text, params: {} } }, elements: { map: { params: { tracks: [{ id: 'a', track: ids.file }] } } } },
  },
  displaced: [{ from: 'spread', box: 'hero', state: { photo: ids.replaced, params: { tilt: ids.file } } }],
});

test('every state and replaced box is listed, in order', () => {
  const spread = projectSchema.parse({ schemaVersion: 2, title: 'Book', template: { id: 't', version: '1' },
    spreads: [{ id: 's', definition: 'full', boxes: { own: { photo: 'own' } }, ...paged({ photo: 'p', text: 't', file: 'f', replaced: 'r' }) }] }).spreads[0];
  assert.deepEqual(storedStates(spread).map(({ location }) => location), ['spread', 'left', 'right']);
  assert.deepEqual(storedBoxes(spread).map(({ location, box, state, displaced }) => [location, box, state.photo ?? state.text, displaced]),
    [['spread', 'own', 'own', undefined], ['left', 'hero', 'p', undefined], ['right', 'story', 't', undefined], ['spread', 'hero', 'r', 0]]);
});

test('asset usage, file assignment and kept content read page states and replaced content', () => {
  const project: Project = projectSchema.parse({ schemaVersion: 2, title: 'Book', template: { id: 't', version: '1' },
    texts: { t: 'texts/t.md' }, files: { f: 'files/f.gpx' },
    spreads: [{ id: 's', definition: 'full', ...paged({ photo: 'p', text: 't', file: 'f', replaced: 'r' }) }] });
  const photoIndex = Object.fromEntries(['p', 'r', 'unused'].map((id) => [id, { path: 'photos/' + id + '.jpg' }]));
  const usage = assetUsage({ project, photoIndex }, ['2–3']);
  assert.deepEqual(usage.photo.p, [{ spread: 's', pages: '2–3' }]);
  assert.deepEqual(usage.photo.r, [{ spread: 's', pages: '2–3' }], 'replaced content is still the book\'s');
  assert.deepEqual(usage.text.t, [{ spread: 's', pages: '2–3' }]);
  assert.deepEqual(usage.file.f, [{ spread: 's', pages: '2–3' }]);
  assert.equal(usage.photo.unused, undefined);
  // Without layouts every stored box counts; with them, only what is shown (the spread's own layout here).
  assert.deepEqual(Object.keys(sourceUsage(project, ['2–3']).photo).sort(), ['p', 'r']);
  const layouts: Layouts = { full: { label: 'Full', span: 'spread', parameters: {}, boxes: {}, elements: {} } };
  assert.deepEqual(sourceUsage(project, ['2–3'], layouts), { photo: {}, text: {} });
  assert.deepEqual(keptOutside(project.spreads[0], layouts).map(({ source, location, replaced }) => [source, location, !!replaced]),
    [['p', 'left', false], ['t', 'right', false], ['r', 'spread', true]]);

  assert.equal(fileAssigned(project, 'f'), true);
  clearFileAssignments(project, ['f']);
  assert.equal(fileAssigned(project, 'f'), false);
  const [spread] = project.spreads;
  assert.deepEqual(spread.pages?.left?.params, {});
  assert.deepEqual(spread.pages?.right?.elements.map.params, { tracks: [{ id: 'a' }] });
  assert.deepEqual(spread.displaced?.[0].state.params, {});
});
