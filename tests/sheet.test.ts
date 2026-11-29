import assert from 'node:assert/strict';
import { test } from 'node:test';
import { sheetTemplate } from '../src/cover-sheet';
import { writeEdit } from '../src/editing';
import type { EditTarget } from '../src/editing';
import { coverInstance, sheetIdentifier, sheetIn } from '../src/project';
import type { Project } from '../src/project';

const state = (definition: string) => ({ definition, params: {}, boxes: {}, elements: {} });
const project = { params: {}, spreads: [{ id: 'first', ...state('panorama') }], cover: state('wrap') } as unknown as Project;

test('a sheet is a spread or the cover, found by its ID', () => {
  assert.equal(sheetIn(project, 'first'), project.spreads[0]);
  // The cover's own state, so that what an edit writes through it is saved with the cover.
  assert.equal(sheetIn(project, coverInstance), project.cover);
  assert.equal(sheetIn({ spreads: project.spreads }, coverInstance), undefined);
  assert.equal(sheetIn(project, 'gone'), undefined);
  assert.equal(sheetIdentifier.safeParse(coverInstance).success, true);
  assert.equal(sheetIdentifier.safeParse('first').success, true);
  assert.equal(sheetIdentifier.safeParse('.other').success, false);
});

test('a sheet reads its layouts from the template: the cover its cover layouts for the format in use', () => {
  const template: { formatId: string; spreads: Record<string, { label: string }>; coverLayouts: Record<string, { label: string; formats?: string[] }> } =
    { formatId: 'square', spreads: { panorama: { label: 'Panorama' } }, coverLayouts: { wrap: { label: 'Wrap' }, jacket: { label: 'Jacket', formats: ['other'] } } };
  assert.equal(sheetTemplate(template, 'first'), template);
  const cover = sheetTemplate(template, coverInstance);
  assert.deepEqual(cover.spreads, { wrap: { label: 'Wrap', span: 'spread' } });
  // One object per template, so what is memoized on it holds.
  assert.equal(sheetTemplate(template, coverInstance), cover);
});

test('an edit writes a parameter of the cover as it writes a spread\'s', () => {
  const files = structuredClone(project);
  const target = { scope: 'spread', key: 'title' } as EditTarget;
  writeEdit(files, coverInstance, target, 'On the cover');
  writeEdit(files, 'first', target, 'On the spread');
  assert.equal(files.cover!.params.title, 'On the cover');
  assert.equal(files.spreads[0].params.title, 'On the spread');
});
