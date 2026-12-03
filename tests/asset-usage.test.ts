import assert from 'node:assert/strict';
import { test } from 'node:test';
import { asideText, assetPageLabels, assetUsage, clearFileAssignments, fileAssigned, fileExtensions, shownAssetUsage, usageLabel } from '../src/asset-usage';
import { assetMenu } from '../src/asset-menu';
import type { ProjectSummary } from '../src/desktop';
import type { SourceUsage } from '../src/editing';
import { coverInstance, projectSchema } from '../src/project';
test('Assets and placement menus use the same page labels as the book canvas', () => {
  const summary: ProjectSummary = { id: 'book', folder: 'Book', photos: {}, photoSizes: {}, texts: {},
    pageLabels: { one: '4–5' }, photoIndex: { photo: { path: 'photos/photo.jpg' } },
    project: projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [
      { id: 'one', definition: 'full', boxes: { hero: { photo: 'photo' } } },
    ] }) };
  assert.deepEqual(assetPageLabels(summary), ['4–5']);
  const placements = assetMenu(summary, ['photo:photo']).find(item => typeof item === 'object' && 'command' in item && item.command === 'asset-placements');
  assert.ok(placements && typeof placements === 'object' && 'items' in placements);
  assert.equal(placements.items?.[0] && typeof placements.items[0] === 'object' && 'label' in placements.items[0] ? placements.items[0].label : undefined, 'Pages 4–5');
});

test('unused detection includes document, layout, box and element parameter references', () => {
  const project = projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' },
    params: { cover: 'cover', file: 'route' }, files: { route: 'files/route.gpx' }, texts: { story: 'texts/story.md' },
    spreads: [{ id: 's', definition: 'a', params: { photo: 'map' }, boxes: { other: { params: { alternate: 'alternate' } } }, elements: { stamp: { params: { text: 'story' } } } }] });
  const usage = assetUsage({ project, photoIndex: Object.fromEntries(['cover', 'map', 'alternate', 'unused'].map((id) => [id, { path: 'photos/' + id + '.jpg' }])) }, ['2–3']);
  assert.equal(usage.photo.cover[0].pages, 'Book settings');
  assert.equal(usage.photo.map[0].spread, 's');
  assert.equal(usage.photo.alternate[0].spread, 's');
  assert.equal(usage.text.story[0].spread, 's');
  assert.equal(usage.file.route[0].pages, 'Book settings');
  assert.equal(usage.photo.unused, undefined);
});

test('cover placements include layout, element and active box parameters', () => {
  const summary: ProjectSummary = { id: 'book', folder: 'Book', photos: {}, photoSizes: {}, texts: {}, coverBoxIds: ['hero'],
    photoIndex: { background: { path: 'photos/background.jpg' }, alternate: { path: 'photos/alternate.jpg' } },
    project: projectSchema.parse({ schemaVersion: 3, title: 'Book', template: { id: 't', version: '1' }, spreads: [],
      texts: { blurb: 'texts/blurb.md', retained: 'texts/retained.md' },
      cover: { definition: 'jacket', params: { background: 'background' }, elements: { text: { params: { source: 'blurb' } } },
        boxes: { hero: { photo: 'background', params: { fallback: 'alternate' } }, old: { params: { source: 'retained' } } } },
    }) };
  const cover = [{ spread: coverInstance, pages: 'Cover', cover: true }];
  const placements = assetUsage(summary, [], summary.coverBoxIds);
  assert.deepEqual(placements.photo, { background: cover, alternate: cover });
  assert.deepEqual(placements.text, { blurb: cover });
  assert.deepEqual(assetMenu(summary, ['markdown:blurb']).find((item) => typeof item === 'object' && 'command' in item && item.command === 'asset-placements'),
    { command: 'asset-placements', items: [{ command: 'asset-jump', label: 'Cover', value: coverInstance }] });

  const boxless = assetUsage(summary, [], []);
  assert.deepEqual(boxless.photo, { background: cover });
  assert.deepEqual(boxless.text, { blurb: cover });
  assert.deepEqual(assetUsage(summary, [], null), { photo: {}, text: {}, file: {} });
  assert.deepEqual(assetUsage(summary, []).text, { blurb: cover, retained: cover });
});

test('content a layout change set aside is not used, and says where it is (UI-016)', () => {
  const files = { photoIndex: Object.fromEntries(['shown', 'aside', 'both', 'cover'].map((id) => [id, { path: 'photos/' + id + '.jpg' }])),
    project: projectSchema.parse({ schemaVersion: 3, title: 'Book', template: { id: 't', version: '1' }, texts: { kept: 'texts/kept.md' },
      cover: { definition: 'jacket', params: {}, elements: {}, boxes: { old: { photo: 'cover' } } }, spreads: [
        { id: 'one', definition: 'two', boxes: { first: { photo: 'shown' }, second: { photo: 'both' }, third: { photo: 'aside' }, story: { text: 'kept' } } },
        { id: 'two', definition: 'two', boxes: { third: { photo: 'both' } } },
      ] }) };
  const layouts = { two: { boxes: { first: { type: 'photo' as const }, second: { type: 'photo' as const } } } };
  const usage: SourceUsage = assetUsage(files, ['38', '39'], [], layouts);
  assert.deepEqual(usage.photo, { shown: [{ spread: 'one', pages: '38' }], both: [{ spread: 'one', pages: '38' }] });
  assert.deepEqual(usage.text, {});
  assert.deepEqual(usage.aside, { photo: { aside: [{ spread: 'one', pages: '38' }], both: [{ spread: 'two', pages: '39' }], cover: [{ spread: coverInstance, pages: 'Cover', cover: true as const }] },
    text: { kept: [{ spread: 'one', pages: '38' }] } });
  assert.equal(asideText(usage.aside?.photo.aside), 'set aside on page 38');
  assert.equal(asideText(usage.aside?.photo.cover), 'set aside on the cover');
  assert.equal(asideText(undefined), undefined);
  // Without the layouts every stored reference counts, as removal needs it to.
  assert.equal(assetUsage(files, ['38', '39']).photo.aside.length, 1);

  const summary: ProjectSummary = { id: 'book', folder: 'Book', photos: {}, photoSizes: {}, texts: {}, pageLabels: { one: '38', two: '39' }, coverBoxIds: [], layoutBoxes: layouts, ...files };
  const jump = (key: string) => assetMenu(summary, [key]).find((item) => typeof item === 'object' && 'command' in item && item.command === 'asset-placements');
  assert.deepEqual(jump('photo:aside'), { command: 'asset-placements', items: [{ command: 'asset-jump', label: 'Page 38 (Set Aside)', value: 'one' }] });
  assert.deepEqual(shownAssetUsage({ ...summary, layoutBoxes: undefined }).photo.aside.length, 1, 'until the template has rendered, nothing is called unused');
});

test('a file held in a list item counts as used, and clearing takes it out of every scope', () => {
  const project = projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' },
    params: { route: 'a' }, files: { a: 'files/a.gpx', b: 'files/b.gpx', c: 'files/c.gpx' },
    spreads: [{ id: 's', definition: 'x', params: {}, boxes: {}, elements: { map: { params: { tracks: [{ id: 'one', track: 'b', label: 'Ride' }, { id: 'two', track: 'c' }] } } } }] });
  const usage = assetUsage({ project, photoIndex: {} }, ['2–3']);
  assert.deepEqual(usage.file.b, [{ spread: 's', pages: '2–3' }]);
  assert.equal(usage.file.c?.length, 1);
  assert.equal(fileAssigned(project, 'b'), true);
  clearFileAssignments(project, ['a', 'b']);
  assert.deepEqual(project.params, {});
  assert.deepEqual(project.spreads[0].elements.map.params, { tracks: [{ id: 'one', label: 'Ride' }, { id: 'two', track: 'c' }] });
  assert.equal(fileAssigned(project, 'a'), false);
  assert.equal(fileAssigned(project, 'c'), true);
});

test('the template\'s file parameters decide which file types can be imported', () => {
  const file = (accept: string[]) => ({ label: 'File', type: 'file' as const, default: '' as const, accept });
  const template = { parameters: { logo: file(['.svg']) }, spreads: { map: { parameters: {}, boxes: {},
    elements: { route: { parameters: { track: file(['.gpx', '.kml']), tracks: { label: 'Tracks', type: 'list' as const, item: { track: file(['.gpx', '.fit']) }, default: [] } } } } } } };
  assert.deepEqual(fileExtensions(template).sort(), ['.fit', '.gpx', '.kml', '.svg']);
  assert.deepEqual(fileExtensions(undefined), []);
  assert.equal(usageLabel('4–5'), 'Pages 4–5');
  assert.equal(usageLabel('Book settings'), 'Book settings');
});

test('a missing photo offers Locate… and Locate Folder…, which finds every missing asset in the folder (F-045)', () => {
  const summary: ProjectSummary = { id: 'book', folder: 'Book', photos: {}, photoSizes: {}, texts: {},
    photoIndex: { a: { path: '/elsewhere/a.jpg', linked: true }, b: { path: '/elsewhere/b.jpg', linked: true } },
    sources: { 'photo:a': { state: 'unapproved' }, 'photo:b': { state: 'unapproved' } },
    project: projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [] }) } as unknown as ProjectSummary;
  const commands = (keys: string[]) => assetMenu(summary, keys).flatMap((item) => typeof item === 'object' && 'command' in item ? [item.command] : []);
  assert.ok(commands(['photo:a']).includes('asset-locate'));
  assert.ok(commands(['photo:a']).includes('asset-locate-folder'));
  assert.ok(!commands(['photo:a', 'photo:b']).includes('asset-locate'));
  assert.ok(commands(['photo:a', 'photo:b']).includes('asset-locate-folder'));
});

test('a linked text that an app owns offers Open in that app in place of Edit in Default App', () => {
  const summary: ProjectSummary = { id: 'book', folder: 'Book', photos: {}, photoSizes: {}, photoIndex: {}, texts: { day: 'Text.', plain: 'Text.' },
    sources: { 'markdown:day': { state: 'available', openIn: { id: 'obsidian', label: 'Obsidian' } }, 'markdown:plain': { state: 'available' } },
    project: projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [],
      texts: { day: { path: '/Vault/Portugal/Day.md', linked: true }, plain: { path: '/Notes/Plain.md', linked: true } } }) } as unknown as ProjectSummary;
  const commands = (keys: string[]) => assetMenu(summary, keys).flatMap((item) => typeof item === 'object' && 'command' in item ? [item.command] : []);
  const day = commands(['markdown:day']);
  assert.ok(day.includes('asset-open-app') && !day.includes('asset-open'));
  assert.ok(commands(['markdown:plain']).includes('asset-open'));
  // The menu names the app; nothing else in the renderer does.
  const item = assetMenu(summary, ['markdown:day']).find((entry) => typeof entry === 'object' && 'command' in entry && entry.command === 'asset-open-app');
  assert.equal(item && typeof item === 'object' && 'label' in item ? item.label : undefined, 'Open in Obsidian');
  assert.ok(!commands(['markdown:plain']).includes('asset-open-app'));
  assert.ok(!commands(['markdown:day', 'markdown:plain']).includes('asset-open-app'));
});
