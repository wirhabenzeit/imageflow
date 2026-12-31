import assert from 'node:assert/strict';
import { test } from 'node:test';
import { assetUsage } from '../src/asset-usage';
import { sourceUsage } from '../src/editing';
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
