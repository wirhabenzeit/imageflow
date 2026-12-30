import assert from 'node:assert/strict';
import test from 'node:test';
import { createHash } from 'node:crypto';
import { findCommonAncestor, formatMergeConflicts, isAncestor, mergeBookStates, mergeIdSequence, mergeMarkdown, mergeTextLines } from '../src/sync-merge';
import type { MergeManifestInput } from '../src/sync-merge';

const sha = (text: string) => createHash('sha256').update(text).digest('hex');

const baseProject = (): Record<string, unknown> => ({
  schemaVersion: 1,
  title: 'Portugal',
  bookId: '11111111-1111-4111-8111-111111111111',
  template: { id: 'travel', version: '1.0.0' },
  params: { theme: 'light', showNumbers: true },
  texts: { intro: 'texts/intro.md', notes: { path: 'notes.md', linked: true } },
  files: { track: 'files/route.gpx' },
  spreads: [
    {
      id: 'overview',
      definition: 'overview-map',
      params: { zoom: 7.8, longitude: -7.614, latitude: 39.5 },
      boxes: {
        hero: { photo: 'p1', crops: { 'overview-map': { centerX: 0.5, centerY: 0.5, zoom: 1 } }, params: { caption: 'Coast' } },
      },
      elements: {
        map: { params: { zoom: 7.8, longitude: -7.614, showRoute: true } },
      },
    },
    {
      id: 'costa-vicentina',
      definition: 'script',
      params: { accent: '#224466' },
      boxes: { main: { photo: 'p2', params: {} }, story: { text: 'intro', params: {} } },
      elements: {},
    },
  ],
});

const basePhotos = (): Record<string, unknown> => ({
  p1: { path: 'photos/p1.jpg', caption: 'Lisbon', title: 'Alfama' },
  p2: { path: 'p2.jpg', linked: true, caption: 'Cliffs' },
});

const baseContent = (): Record<string, string> => ({
  'template/index.tsx': sha('export default 1;'),
  'template/styles.css': sha('body { color: black; }'),
  'texts/intro.md': sha('---\ntitle: Intro\n---\nFirst paragraph.\n'),
  'files/route.gpx': sha('<gpx/>'),
});

const baseState = (): MergeManifestInput => ({
  project: baseProject(),
  photos: basePhotos(),
  content: baseContent(),
});

// --- Pure 3-way merge unit tests ---

test('replays the 1 December Portugal incident: merges template, other spread and longitude, flags only zoom', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);

  // This Mac: reworked template/index.tsx + styles.css, moved overview map west (longitude) and zoomed in (zoom 8.35).
  local.content['template/index.tsx'] = sha('export default "redesign";');
  local.content['template/styles.css'] = sha('body { color: navy; }');
  const localOverview = (local.project.spreads as Record<string, unknown>[])[0];
  ((localOverview.elements as Record<string, { params: Record<string, unknown> }>).map.params).longitude = -9.65;
  ((localOverview.elements as Record<string, { params: Record<string, unknown> }>).map.params).zoom = 8.35;

  // Other Mac: switched Costa Vicentina layout to tiles, zoomed overview map out to 7.45 (longitude untouched).
  const remoteOverview = (remote.project.spreads as Record<string, unknown>[])[0];
  ((remoteOverview.elements as Record<string, { params: Record<string, unknown> }>).map.params).zoom = 7.45;
  (remote.project.spreads as Record<string, unknown>[])[1].definition = 'tiles';

  const result = mergeBookStates({ base, local, remote });
  assert.equal(result.ok, true);
  if (!result.ok) return;

  // Template files: local won cleanly.
  assert.deepEqual(result.content['template/index.tsx'], { source: 'local', digest: local.content['template/index.tsx'] });
  assert.deepEqual(result.content['template/styles.css'], { source: 'local', digest: local.content['template/styles.css'] });
  // Costa Vicentina: remote's tiles layout kept cleanly.
  assert.equal(result.project.spreads[1].definition, 'tiles');
  // Overview map: local's longitude merged cleanly with remote's provisional zoom.
  assert.equal(result.project.spreads[0].elements.map.params.longitude, -9.65);
  assert.equal(result.project.spreads[0].elements.map.params.zoom, 7.45);
  // Exactly one conflict: zoom.
  assert.equal(result.conflicts.length, 1);
  assert.equal(result.conflicts[0].kind, 'element-param');
  assert.deepEqual(result.conflicts[0].path, ['spreads', 'overview', 'elements', 'map', 'params', 'zoom']);
  assert.match(result.conflicts[0].label, /zoom.*7\.45.*8\.35/);
});

test('a cover the other Mac chose merges with a title edited here, as neither Mac wrote a cover of its own before', () => {
  // The editor completes an empty cover in memory only (storedCover), so a Mac that edited something else saved no `cover`:
  // against a base without one, only the other Mac changed it.
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);
  local.project.title = 'Portugal 2026';
  remote.project.cover = { definition: 'cover-b', params: { spine: 'Portugal' }, boxes: { front: { photo: 'p1', params: {} } }, elements: {} };
  const result = mergeBookStates({ base, local, remote });
  assert.equal(result.ok, true);
  if (!result.ok) return;
  assert.deepEqual(result.conflicts, []);
  assert.equal(result.project.title, 'Portugal 2026');
  assert.deepEqual(result.project.cover, remote.project.cover);
  // The other way round, and with no Mac writing a cover: nothing appears.
  const mirrored = mergeBookStates({ base, local: remote, remote: local });
  assert.equal(mirrored.ok && mirrored.conflicts.length, 0);
  assert.deepEqual(mirrored.ok && mirrored.project.cover, remote.project.cover);
  const neither = mergeBookStates({ base, local, remote: structuredClone(base) });
  assert.equal(neither.ok && Object.hasOwn(neither.project, 'cover'), false);
});

test('disjoint edits across pages, boxes, crops, list params, cover and photo metadata merge with zero conflicts', () => {
  const base = baseState();
  base.project.cover = { definition: 'cover-a', params: { spine: 'Portugal' }, boxes: { front: { photo: 'p1', params: {} } }, elements: {} };
  (base.project.spreads as Record<string, unknown>[])[0].pages = {
    left: { definition: 'page-l', params: { pad: 10 }, boxes: {}, elements: {} },
    right: { definition: 'page-r', params: { pad: 10 }, boxes: {}, elements: {} },
  };
  (base.project.params as Record<string, unknown>).stops = [
    { id: 'lisbon', name: 'Lisbon', day: 1 },
    { id: 'porto', name: 'Porto', day: 4 },
  ];

  const local = structuredClone(base);
  const remote = structuredClone(base);

  // Local edits: left page param, cover spine, crop for layout-a, list item field + new item, photo caption, copy into book on p2.
  (((local.project.spreads as Record<string, unknown>[])[0].pages as Record<string, { params: Record<string, unknown> }>).left.params).pad = 16;
  ((local.project.cover as { params: Record<string, unknown> }).params).spine = 'Portugal 2026';
  (((local.project.spreads as Record<string, unknown>[])[0].boxes as Record<string, { crops: Record<string, unknown> }>).hero.crops)['layout-a'] = { centerX: 0.2, centerY: 0.3, zoom: 1.5 };
  (local.project.params as { stops: Record<string, unknown>[] }).stops[0].name = 'Lisboa';
  (local.project.params as { stops: Record<string, unknown>[] }).stops.push({ id: 'faro', name: 'Faro', day: 7 });
  (local.photos.p1 as Record<string, unknown>).caption = 'Alfama roofs';
  local.photos.p2 = { path: 'photos/p2.jpg', caption: 'Cliffs' }; // Copy into Book

  // Remote edits: right page param, crop for layout-b, rotation on hero, other list item field + new item, photo title & p2 caption.
  (((remote.project.spreads as Record<string, unknown>[])[0].pages as Record<string, { params: Record<string, unknown> }>).right.params).pad = 24;
  (((remote.project.spreads as Record<string, unknown>[])[0].boxes as Record<string, { crops: Record<string, unknown>; rotation?: number }>).hero.crops)['layout-b'] = { centerX: 0.8, centerY: 0.4, zoom: 2 };
  ((remote.project.spreads as Record<string, unknown>[])[0].boxes as Record<string, { rotation?: number }>).hero.rotation = 90;
  (remote.project.params as { stops: Record<string, unknown>[] }).stops[1].day = 5;
  (remote.project.params as { stops: Record<string, unknown>[] }).stops.push({ id: 'sagres', name: 'Sagres', day: 8 });
  (remote.photos.p1 as Record<string, unknown>).title = 'Sunset';
  (remote.photos.p2 as Record<string, unknown>).caption = 'Atlantic cliffs';

  const result = mergeBookStates({ base, local, remote });
  assert.equal(result.ok, true);
  if (!result.ok) return;
  assert.deepEqual(result.conflicts, []);
  assert.equal(result.project.schemaVersion, 5, 'rotation bumps format to 5 automatically');
  assert.equal(result.project.cover?.params.spine, 'Portugal 2026');
  assert.equal(result.project.spreads[0].pages?.left?.params.pad, 16);
  assert.equal(result.project.spreads[0].pages?.right?.params.pad, 24);
  assert.deepEqual(Object.keys(result.project.spreads[0].boxes.hero.crops ?? {}).sort(), ['layout-a', 'layout-b', 'overview-map']);
  assert.equal(result.project.spreads[0].boxes.hero.rotation, 90);
  const stops = result.project.params.stops as { id: string; name: string; day: number }[];
  assert.deepEqual(stops.map((s) => s.id), ['lisbon', 'porto', 'sagres', 'faro']);
  assert.equal(stops[0].name, 'Lisboa');
  assert.equal(stops[1].day, 5);
  assert.equal(result.photos.p1.caption, 'Alfama roofs');
  assert.equal(result.photos.p1.title, 'Sunset');
  assert.equal(result.photos.p2.path, 'photos/p2.jpg', 'Copy into Book kept');
  assert.equal(result.photos.p2.linked, undefined);
  assert.equal(result.photos.p2.caption, 'Atlantic cliffs', 'remote caption merged with local Copy into Book');
});

test('box schema invariants stay valid on photo vs text collision and replace-vs-crop collision', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);

  // Local replaces hero photo p1 with text intro; remote adjusts crop on p1.
  ((local.project.spreads as Record<string, unknown>[])[0].boxes as Record<string, unknown>).hero = { text: 'intro', params: { pad: 4 } };
  (((remote.project.spreads as Record<string, unknown>[])[0].boxes as Record<string, { crops: Record<string, { zoom: number }> }>).hero.crops)['overview-map'].zoom = 2.5;

  const result = mergeBookStates({ base, local, remote });
  assert.equal(result.ok, true);
  if (!result.ok) return;
  assert.equal(result.conflicts.length, 1);
  assert.equal(result.conflicts[0].kind, 'box');
  // Remote won provisionally with p1 + zoom 2.5, never mixing photo + text; box param from local still merged.
  assert.equal(result.project.spreads[0].boxes.hero.photo, 'p1');
  assert.equal(result.project.spreads[0].boxes.hero.text, undefined);
  assert.equal(result.project.spreads[0].boxes.hero.crops?.['overview-map']?.zoom, 2.5);
  assert.equal(result.project.spreads[0].boxes.hero.params.pad, 4);
});

test('spread order merges disjoint moves, inserts and deletes, and flags conflicting moves and delete-vs-edit', () => {
  // Disjoint moves: S5 moved after S1 on local, S3 moved after S6 on remote.
  const disjoint = mergeIdSequence(
    ['s1', 's2', 's3', 's4', 's5', 's6'],
    ['s1', 's5', 's2', 's3', 's4', 's6'],
    ['s1', 's2', 's4', 's5', 's6', 's3'],
    { kept: new Set(['s1', 's2', 's3', 's4', 's5', 's6']), prefer: 'remote' },
  );
  assert.equal(disjoint.conflicted, false);
  assert.deepEqual(disjoint.ids, ['s1', 's5', 's2', 's4', 's6', 's3']);

  // Conflicting moves of the same spread s5 to different anchors.
  const conflicting = mergeIdSequence(
    ['s1', 's2', 's3', 's4', 's5'],
    ['s5', 's1', 's2', 's3', 's4'],
    ['s1', 's2', 's5', 's3', 's4'],
    { kept: new Set(['s1', 's2', 's3', 's4', 's5']), prefer: 'remote' },
  );
  assert.equal(conflicting.conflicted, true);
  assert.deepEqual(conflicting.movedConflicts, ['s5']);
  assert.deepEqual(conflicting.ids, ['s1', 's2', 's5', 's3', 's4']);

  // Delete-vs-edit on a spread preserves the edited spread and flags a conflict.
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);
  (local.project.spreads as Record<string, unknown>[]).splice(1, 1); // delete costa-vicentina locally
  (remote.project.spreads as Record<string, unknown>[])[1].definition = 'tiles'; // edit remotely
  const merged = mergeBookStates({ base, local, remote });
  assert.equal(merged.ok, true);
  if (!merged.ok) return;
  assert.deepEqual(merged.project.spreads.map((s) => s.id), ['overview', 'costa-vicentina']);
  assert.equal(merged.project.spreads[1].definition, 'tiles');
  assert.equal(merged.conflicts.some((c) => c.kind === 'spread-delete-edit'), true);
});

test('displaced content merges as a multiset without losing either Mac’s set-aside items', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);
  (local.project.spreads as Record<string, unknown>[])[0].displaced = [{ from: 'spread', box: 'extra1', state: { photo: 'p1', params: {} } }];
  (remote.project.spreads as Record<string, unknown>[])[0].displaced = [{ from: 'spread', box: 'extra2', state: { photo: 'p2', params: {} } }];
  const merged = mergeBookStates({ base, local, remote });
  assert.equal(merged.ok, true);
  if (!merged.ok) return;
  assert.equal(merged.conflicts.length, 0);
  assert.deepEqual(merged.project.spreads[0].displaced?.map((d) => d.box).sort(), ['extra1', 'extra2']);
});

test('cross-file referential integrity retains photos, texts and files deleted on one Mac but placed on the other', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);

  // Local deletes p2, text intro and file track (and clears costa-vicentina's references to them).
  delete local.photos.p2;
  delete (local.project.texts as Record<string, unknown>).intro;
  delete (local.project.files as Record<string, unknown>).track;
  delete local.content['texts/intro.md'];
  delete local.content['files/route.gpx'];
  (local.project.spreads as Record<string, unknown>[])[1].boxes = {};

  // Remote adds a new spread referencing p2, intro, and track!
  (remote.project.spreads as Record<string, unknown>[]).push({
    id: 'extra',
    definition: 'script',
    params: { gpx: 'track' },
    boxes: { a: { photo: 'p2', params: {} }, b: { text: 'intro', params: {} } },
    elements: {},
  });

  const merged = mergeBookStates({ base, local, remote });
  assert.equal(merged.ok, true);
  if (!merged.ok) return;
  assert.ok(merged.photos.p2, 'photo retained');
  assert.ok(merged.project.texts.intro, 'text entry retained');
  assert.ok(merged.project.files.track, 'file entry retained');
  assert.ok(merged.content['texts/intro.md'], 'owned text content retained');
  assert.ok(merged.content['files/route.gpx'], 'owned file content retained');
  assert.equal(merged.conflicts.length, 3);
});

test('unknown additive keys survive 3-way merge without being dropped', () => {
  const base = baseState();
  base.project.futureRoot = 'v1';
  const local = structuredClone(base);
  const remote = structuredClone(base);
  local.project.futureLocal = { ok: true };
  remote.project.futureRemote = 42;
  const merged = mergeBookStates({ base, local, remote });
  assert.equal(merged.ok, true);
  if (!merged.ok) return;
  assert.equal(merged.conflicts.length, 0);
  const raw = merged.project as unknown as Record<string, unknown>;
  assert.equal(raw.futureRoot, 'v1');
  assert.deepEqual(raw.futureLocal, { ok: true });
  assert.equal(raw.futureRemote, 42);
});

test('Markdown 3-way merge merges YAML frontmatter by key and body lines via diff3', () => {
  const base = '---\ntitle: Portugal\nauthor: Dominik\n---\nLine one.\nLine two.\nLine three.\nLine four.\n';
  const local = '---\ntitle: Portugal 2026\nauthor: Dominik\n---\nLine one edited.\nLine two.\nLine three.\nLine four.\n';
  const remote = '---\ntitle: Portugal\nauthor: Dominik\ndate: 2026-12-01\n---\nLine one.\nLine two.\nLine three.\nLine four edited.\n';
  const clean = mergeMarkdown(base, local, remote);
  assert.deepEqual(clean.conflicts, []);
  assert.match(clean.text, /title: Portugal 2026/);
  assert.match(clean.text, /date: 2026-12-01/);
  assert.match(clean.text, /Line one edited\.\nLine two\.\nLine three\.\nLine four edited\.\n$/);

  // Overlapping line edit conflicts cleanly without leaving git conflict markers.
  const collide = mergeTextLines('A\nB\nC\n', 'A\nB local\nC\n', 'A\nB remote\nC\n', 'remote');
  assert.equal(collide.conflicted, true);
  assert.equal(collide.text, 'A\nB remote\nC\n');
  assert.doesNotMatch(collide.text, /<<<<<<</);
});

test('a front matter that ends its file is closed before a body the other side adds', () => {
  const base = '---\ntitle: Harbour\n---';
  const titled = '---\ntitle: Harbour at dawn\n---';
  const written = '---\ntitle: Harbour\n---\nBody.\n';
  const expected = '---\ntitle: Harbour at dawn\n---\nBody.\n';
  for (const prefer of ['local', 'remote'] as const) {
    assert.deepEqual(mergeMarkdown(base, titled, written, prefer), { text: expected, conflicts: [] });
    assert.deepEqual(mergeMarkdown(base, written, titled, prefer), { text: expected, conflicts: [] });
  }
  const crlf = (text: string) => text.replace(/\n/g, '\r\n');
  assert.equal(mergeMarkdown(crlf(base), crlf(written), crlf(titled)).text, crlf(expected));
  // Only the header's comment differs, so both sides have the same fields and the preferred side's header is taken.
  assert.equal(mergeMarkdown(base, written, '---\ntitle: Harbour # draft\n---').text, '---\ntitle: Harbour # draft\n---\nBody.\n');
  // Without a body, nothing is added.
  assert.equal(mergeMarkdown(base, '---\ntitle: Harbour # draft\n---', titled).text, titled);
});

test('a front matter with .inf and .nan merges', () => {
  const base = '---\ntitle: Harbour\nlow: -.inf\nodd: .nan\nlist: [.inf, 1]\n---\nOne.\nTwo.\n';
  // Only the bodies and one header changed: that header is kept as it was written.
  assert.deepEqual(mergeMarkdown(base, base.replace('title: Harbour', 'title: Dawn'), base.replace('Two', 'Three')),
    { text: base.replace('title: Harbour', 'title: Dawn').replace('Two', 'Three'), conflicts: [] });
  // Both headers changed.
  assert.deepEqual(mergeMarkdown(base, base.replace('title: Harbour', 'title: Dawn'), base.replace('-.inf', '.inf')),
    { text: '---\ntitle: Dawn\nlow: .inf\nodd: .nan\nlist:\n  - .inf\n  - 1\n---\nOne.\nTwo.\n', conflicts: [] });
  assert.deepEqual(mergeMarkdown(base, base.replace('-.inf', '.inf'), base.replace('-.inf', '.nan')).conflicts,
    [{ field: 'low', local: Infinity, remote: NaN, winner: 'remote' }]);
});

test('a front matter with tagged YAML values is merged by line and keeps its bytes', () => {
  const header = '---\ntitle: Harbour\nd: !!timestamp 2026-01-01\nb: !!binary aGk=\ns: !!set {x, y}\n---\n';
  const base = header + 'One.\nTwo.\nThree.\n';
  assert.deepEqual(mergeMarkdown(base, base.replace('One.', 'First.'), base.replace('Three.', 'Third.')),
    { text: header + 'First.\nTwo.\nThird.\n', conflicts: [] });
  // One side changes another line of the header.
  assert.deepEqual(mergeMarkdown(base, base.replace('Harbour', 'Dawn'), base.replace('Three.', 'Third.')),
    { text: header.replace('Harbour', 'Dawn') + 'One.\nTwo.\nThird.\n', conflicts: [] });
  // A header only one side has is not compared, so it is still taken apart from the body.
  assert.deepEqual(mergeMarkdown('One.\nTwo.\n', header + 'One.\nTwo.\n', 'First.\nTwo.\n'), { text: header + 'First.\nTwo.\n', conflicts: [] });
});

test('a front matter that refers to itself is merged by line', () => {
  const header = '---\nd: &x\n  y: *x\n---\n';
  const base = header + 'One.\nTwo.\nThree.\n';
  assert.deepEqual(mergeMarkdown(base, base.replace('One.', 'First.'), base.replace('Three.', 'Third.')),
    { text: header + 'First.\nTwo.\nThird.\n', conflicts: [] });
  // An anchor used twice is no cycle: both headers are merged by key.
  const shared = '---\na: &x {n: 1}\nb: *x\nt: 1\nu: 1\n---\n';
  assert.deepEqual(mergeMarkdown(shared, shared.replace('t: 1', 't: 2'), shared.replace('u: 1', 'u: 2')).conflicts, []);
});

test('a placeholder in a front matter survives when both sides change the header', () => {
  const base = '---\ncreated: {{date}}\ntitle: A\nplace: P\n---\nOne.\nTwo.\n';
  const titled = base.replace('title: A', 'title: B');
  // Each side changes a line of its own, next to each other: both edits are kept, and every other byte.
  for (const prefer of ['local', 'remote'] as const) {
    assert.deepEqual(mergeMarkdown(base, titled, base.replace('place: P', 'place: Q').replace('Two.', 'Second.'), prefer),
      { text: '---\ncreated: {{date}}\ntitle: B\nplace: Q\n---\nOne.\nSecond.\n', conflicts: [] });
  }
  // One edit covers the line the other side changed: the lines of the preferred side, and a conflict over the text.
  const both = titled.replace('place: P', 'place: Q'), other = base.replace('title: A', 'title: C');
  assert.deepEqual(mergeMarkdown(base, both, other), { text: other, conflicts: [{ winner: 'remote' }] });
  assert.deepEqual(mergeMarkdown(base, both, other, 'local'), { text: both, conflicts: [{ winner: 'local' }] });
});

test('any collection as a key keeps its bytes when both sides change the front matter', () => {
  const shapes = ['? [a, b]\n: 1', '[a]: 1', '{a: 1}: b', 'deep:\n  - made: {{date:YYYY-MM-DD}}', 'x: &x [a]\nuses:\n  *x : 1', '? !!timestamp 2026-01-01\n: 1'];
  for (const shape of shapes) {
    const base = `---\ntitle: A\n${shape}\nplace: P\n---\nBody.\n`;
    assert.deepEqual(mergeMarkdown(base, base.replace('title: A', 'title: B'), base.replace('place: P', 'place: Q')),
      { text: `---\ntitle: B\n${shape}\nplace: Q\n---\nBody.\n`, conflicts: [] }, shape);
  }
});

test('a front matter is merged by key as before where no collection as a key is written back', () => {
  const base = '---\ntitle: A\nplace: P\ncreated: {{date}}\n---\nBody.\n';
  // Without such a key, edits that touch the same lines merge field by field.
  const plain = base.replace('{{date}}', '2026-01-01');
  assert.deepEqual(mergeMarkdown(plain, plain.replace('title: A\nplace: P', 'title: B\nplace: Q'), plain.replace('title: A', 'title: C')),
    { text: '---\ntitle: C\nplace: Q\ncreated: 2026-01-01\n---\nBody.\n', conflicts: [{ field: 'title', local: 'B', remote: 'C', winner: 'remote' }] });
  // One side filled the placeholder in: the merged header has none to destroy.
  const filled = base.replace('place: P\ncreated: {{date}}', 'place: Q\ncreated: 2026-01-01');
  assert.deepEqual(mergeMarkdown(base, filled, base.replace('title: A\nplace: P', 'title: C\nplace: P\nlang: de')),
    { text: '---\ntitle: C\nplace: Q\ncreated: 2026-01-01\nlang: de\n---\nBody.\n', conflicts: [] });
  // Only the comment differs, or only one side changed the header: it is taken as it was written.
  assert.deepEqual(mergeMarkdown(base, base.replace('title: A', 'title: A # one'), base.replace('title: A', 'title: A # two')),
    { text: base.replace('title: A', 'title: A # two'), conflicts: [] });
  assert.deepEqual(mergeMarkdown(base, base.replace('title: A', 'title: A # one'), base.replace('title: A', 'title: C')),
    { text: base.replace('title: A', 'title: C'), conflicts: [] });
});

test('the choice in a conflict over a placeholder is asked for once, and applied', () => {
  const text = (created: string, title: string) => `---\ncreated: ${created}\ntitle: ${title}\n---\nBody.\n`;
  const base = baseState();
  const path = Object.keys(base.content).find((key) => key.startsWith('texts/'))!;
  const local = structuredClone(base), remote = structuredClone(base);
  local.content[path] = 'local';
  remote.content[path] = 'remote';
  const input = { base, local, remote, texts: { [path]: { base: text('{{now}}', 'A'), local: text('{{date}}', 'B'), remote: text('2026-01-01', 'C') } } };
  const asked = mergeBookStates(input);
  assert.equal(asked.ok, true);
  if (!asked.ok) return;
  assert.deepEqual(asked.conflicts.map((c) => [c.id, c.label]), [[`text-content:content/${path}`, `${path} (overlapping edits)`]]);
  for (const side of ['local', 'remote'] as const) {
    const merged = mergeBookStates({ ...input, choices: { defaultSide: side === 'local' ? 'remote' : 'local', byId: { [asked.conflicts[0].id]: side } } });
    assert.equal(merged.ok && merged.content[path].source === 'merged' && merged.content[path].text, input.texts[path][side]);
  }
});

// The header of the cases below, one field per line.
const placeholderHeader = ['created: {{date}}', 'title: A', 'place: P', 'mood: M', 'end: E'];
const withHeader = (fields: readonly string[], body = 'One.\nTwo.\nThree.\n') => `---\n${fields.join('\n')}\n---\n${body}`;

test('a line merge that would make the header unreadable takes one side’s header, as a conflict', () => {
  const [created, title, place, mood, end] = placeholderHeader;
  const cases: Record<string, [base: string[], local: string[], remote: string[]]> = {
    'a field added in two places': [placeholderHeader, [created, 'caption: L', title, place, mood, end], [...placeholderHeader, 'caption: R']],
    'a rename and an added field': [placeholderHeader, [created, title, 'location: P', mood, end], [...placeholderHeader, 'location: X']],
    'child lines below a changed line': [['title:', place, end], ['title: {{date}}', place, end], ['title:', '  k: 1', end]],
    'a first line that does not look like YAML': [['[a]: 1', title, place, end], ['[a]: 1', 'caption: L', title, place, end], ['[a]: 1', title, place, end, 'caption: R']],
    'a tagged value (#621)': [['d: !!timestamp 2026-01-01', title, end], ['d: !!timestamp 2026-01-01', 'caption: L', title, end], ['d: !!timestamp 2026-01-01', title, end, 'caption: R']],
  };
  for (const [name, [base, local, remote]] of Object.entries(cases)) {
    // The body still merges by line.
    const texts = [withHeader(base), withHeader(local, 'First.\nTwo.\nThree.\n'), withHeader(remote, 'One.\nTwo.\nThird.\n')] as const;
    assert.deepEqual(mergeMarkdown(...texts), { text: withHeader(remote, 'First.\nTwo.\nThird.\n'), conflicts: [{ winner: 'remote' }] }, name);
    assert.deepEqual(mergeMarkdown(...texts, 'local'), { text: withHeader(local, 'First.\nTwo.\nThird.\n'), conflicts: [{ winner: 'local' }] }, name);
    // A conflict in the body is part of the same one, and takes the same side.
    const both = [withHeader(base), withHeader(local, 'L.\nTwo.\nThree.\n'), withHeader(remote, 'R.\nTwo.\nThree.\n')] as const;
    assert.deepEqual(mergeMarkdown(...both), { text: both[2], conflicts: [{ winner: 'remote' }] }, name);
    assert.deepEqual(mergeMarkdown(...both, 'remote', () => 'local'), { text: both[1], conflicts: [{ winner: 'local' }] }, name);
  }
  // A header that ends its file stays closed when the other side adds a body.
  const [base, local, remote] = cases['a field added in two places'];
  assert.deepEqual(mergeMarkdown(withHeader(base, '').trimEnd(), withHeader(local, 'Body.\n'), withHeader(remote, '').trimEnd()),
    { text: withHeader(remote, 'Body.\n'), conflicts: [{ winner: 'remote' }] });
});

test('an unreadable line merge with a side that has no header loses no text', () => {
  // The base has a field twice, so the texts merge by line. One Mac repairs that, the other deletes the opening fence.
  const base = '---\na: 1\nb: 2\na: 3\n---\nOne.\n';
  const local = '--- \na: 1\nb: 2\nc: 3\n---\nOne.\n', remote = 'a: 1\nc: 4\nb: 2\na: 3\n---\nOne.\n';
  // By line this side's header would have `c` twice. Its own is taken, with the other side's text, which is all body.
  assert.deepEqual(mergeMarkdown(base, local, remote, 'local'), { text: '--- \na: 1\nb: 2\nc: 3\n---\n' + remote, conflicts: [{ winner: 'local' }] });
  // Without the fence there is no header to break.
  assert.deepEqual(mergeMarkdown(base, local, remote), { text: 'a: 1\nc: 4\nb: 2\nc: 3\n---\nOne.\n', conflicts: [{ winner: 'remote' }] });
});

test('with a placeholder in the header, fields both sides add at its end are one conflict', () => {
  // By key both would be kept, but the placeholder would be destroyed: this is what keeping it costs.
  const base = withHeader(placeholderHeader);
  const local = withHeader([...placeholderHeader, 'caption: L']), remote = withHeader([...placeholderHeader, 'weather: R']);
  assert.deepEqual(mergeMarkdown(base, local, remote), { text: remote, conflicts: [{ winner: 'remote' }] });
  assert.deepEqual(mergeMarkdown(base, local, remote, 'local'), { text: local, conflicts: [{ winner: 'local' }] });
});

test('with a placeholder in the header, a side with other line endings changed every line', () => {
  const [created, title, place, mood, end] = placeholderHeader;
  const base = withHeader(placeholderHeader);
  const local = withHeader([created, 'title: B', place, mood, end]).replace(/\n/g, '\r\n');
  const remote = withHeader([created, title, place, 'mood: N', end]);
  assert.deepEqual(mergeMarkdown(base, local, remote), { text: remote, conflicts: [{ winner: 'remote' }] });
  assert.deepEqual(mergeMarkdown(base, local, remote, 'local'), { text: local, conflicts: [{ winner: 'local' }] });
});

test('a placeholder only one side has is kept', () => {
  const [created, title, place, mood, end] = placeholderHeader;
  const base = withHeader(['created: 2026-01-01', title, place, mood, end]);
  const placed = withHeader([created, title, place, mood, end]), moody = withHeader(['created: 2026-01-01', title, place, 'mood: N', end]);
  const expected = { text: withHeader([created, title, place, 'mood: N', end]), conflicts: [] };
  assert.deepEqual(mergeMarkdown(base, placed, moody), expected);
  assert.deepEqual(mergeMarkdown(base, moody, placed), expected);
});

test('with a placeholder in the header, a field one side deletes and the other moves stays where it was moved', () => {
  // By line the move is a deletion both made and an addition only one made, as for a moved line of the body.
  const [created, title, place, mood, end] = placeholderHeader;
  const base = withHeader(placeholderHeader), deleted = withHeader([created, title, place, end]);
  const moved = withHeader([created, 'title: B', place, end, mood]);
  for (const prefer of ['local', 'remote'] as const) {
    assert.deepEqual(mergeMarkdown(base, deleted, moved, prefer), { text: moved, conflicts: [] });
    assert.deepEqual(mergeMarkdown(base, moved, deleted, prefer), { text: moved, conflicts: [] });
  }
  // A change to the line next to the field overlaps the deletion, so that is asked about, and the field stays as well.
  const beside = withHeader([created, title, 'place: Q', end, mood]);
  assert.deepEqual(mergeMarkdown(base, deleted, beside), { text: beside, conflicts: [{ winner: 'remote' }] });
  assert.deepEqual(mergeMarkdown(base, deleted, beside, 'local'), { text: withHeader([created, title, place, end, mood]), conflicts: [{ winner: 'local' }] });
});

test('a placeholder an older ImageFlow destroyed merges by line with an intact one', () => {
  const [created, title, place, mood, end] = placeholderHeader;
  const damaged = ['created:', '  "{ date }": null'];
  // The damage is an edit like any other: it stays when the other side left the line alone, and so does a repair.
  assert.deepEqual(mergeMarkdown(withHeader(placeholderHeader), withHeader([...damaged, title, place, mood, 'end: F']), withHeader([created, title, 'place: Q', mood, end])),
    { text: withHeader([...damaged, title, 'place: Q', mood, 'end: F']), conflicts: [] });
  assert.deepEqual(mergeMarkdown(withHeader([...damaged, title, place, mood, end]), withHeader([created, title, place, mood, 'end: F']), withHeader([...damaged, title, 'place: Q', mood, end])),
    { text: withHeader([created, title, 'place: Q', mood, 'end: F']), conflicts: [] });
});

test('known: a header edit that leaves its values as they were is undone when the other side edits only the body', () => {
  // Headers are compared by their values, so such an edit counts as none and the preferred side's header is taken. This
  // is wrong and older than the placeholder rules; when it is fixed, the edited header should be kept here.
  const rest = placeholderHeader.slice(1), body = 'One.\nTwo.\nThird.\n';
  const damaged = ['created:', '  "{ date }": null', ...rest];
  assert.deepEqual(mergeMarkdown(withHeader(damaged), withHeader(placeholderHeader), withHeader(damaged, body)), { text: withHeader(damaged, body), conflicts: [] });
  assert.deepEqual(mergeMarkdown(withHeader(rest), withHeader(['# Draft', ...rest]), withHeader(rest, body)), { text: withHeader(rest, body), conflicts: [] });
});

test('a body is added after a front matter that one side removed, or that only one side has', () => {
  const base = '---\nt: 1\n---';
  assert.deepEqual(mergeMarkdown(base, 'Body.\n', '---\nt: 2\n---'),
    { text: '---\nt: 2\n---\nBody.\n', conflicts: [{ field: 'frontmatter', local: 'Removed', remote: 'Edited', winner: 'remote' }] });
  // The other side left the fields as they were, so the removal stands.
  assert.deepEqual(mergeMarkdown(base, 'Body.\n', '---\nt: 1 # one\n---'), { text: 'Body.\n', conflicts: [] });
  // The winning body comes from the side without the header.
  assert.deepEqual(mergeMarkdown('Body', '---\nt: 1\n---', 'Body2\n'), { text: '---\nt: 1\n---\nBody2\n', conflicts: [{ winner: 'remote' }] });
});

test('a body added after a front matter keeps its blank line, its BOM and its line endings', () => {
  const base = '---\nt: 1\n---', titled = '---\nt: 2\n---';
  assert.deepEqual(mergeMarkdown(base, '---\nt: 1\n---\n\nBody.\n', titled), { text: '---\nt: 2\n---\n\nBody.\n', conflicts: [] });
  assert.deepEqual(mergeMarkdown('\uFEFF' + base, '\uFEFF---\nt: 1\n---\nBody.\n', '\uFEFF' + titled), { text: '\uFEFF---\nt: 2\n---\nBody.\n', conflicts: [] });
  const crlf = (text: string) => text.replace(/\n/g, '\r\n');
  assert.deepEqual(mergeMarkdown(crlf(base), '---\nt: 1\n---\nBody.\n', crlf(titled)), { text: '---\r\nt: 2\r\n---\r\nBody.\n', conflicts: [] });
  assert.deepEqual(mergeMarkdown(base, crlf('---\nt: 1\n---\nBody.\n'), titled), { text: '---\nt: 2\n---\nBody.\r\n', conflicts: [] });
});

test('a conflict over a source without a path in the book says that it is linked, not None', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);
  (local.project.texts as Record<string, unknown>).intro = { path: 'intro.md', linked: true };
  (remote.project.texts as Record<string, unknown>).intro = 'texts/other.md';
  (local.project.files as Record<string, unknown>).track = 'files/other.gpx';
  (remote.project.files as Record<string, unknown>).track = { path: 'route.gpx', linked: true };
  // A photo in a Lightroom catalog has no path either.
  const lightroom = { catalog: '11111111-2222-4333-8444-555555555555', uuid: 'AAAAAAAA-2222-4333-8444-555555555555' };
  local.photos.p1 = { lightroom };
  remote.photos.p1 = { path: 'photos/other.jpg' };
  const merged = mergeBookStates({ base, local, remote });
  assert.equal(merged.ok, true);
  if (!merged.ok) return;
  const summaries = Object.fromEntries(merged.conflicts.map((c) => [c.id, [c.localSummary, c.remoteSummary]]));
  assert.deepEqual(summaries['text-ref:texts/intro'], ['Linked on this Mac', '“texts/other.md”']);
  assert.deepEqual(summaries['file-ref:files/track'], ['“files/other.gpx”', 'Linked on other Mac']);
  assert.deepEqual(summaries['photo:photos/p1/locator'], ['This Mac’s source', '“photos/other.jpg”']);
});

test('conflicting template file edits never auto-merge and flag a template-file conflict', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);
  local.content['template/index.tsx'] = sha('local edit');
  remote.content['template/index.tsx'] = sha('remote edit');
  const merged = mergeBookStates({ base, local, remote });
  assert.equal(merged.ok, true);
  if (!merged.ok) return;
  assert.equal(merged.conflicts.length, 1);
  assert.equal(merged.conflicts[0].kind, 'template-file');
  assert.deepEqual(merged.content['template/index.tsx'], { source: 'remote', digest: remote.content['template/index.tsx'] });
});

test('isAncestor walks commit parents and formatMergeConflicts summarises conflicts cleanly', () => {
  const commits = [
    { commitId: 'c1', parents: [] },
    { commitId: 'c2', parents: ['c1'] },
    { commitId: 'c3', parents: ['c2'] },
    { commitId: 'other', parents: [] },
  ];
  assert.equal(isAncestor(commits, 'c1', 'c3'), true);
  assert.equal(isAncestor(commits, 'c3', 'c1'), false);
  assert.equal(isAncestor(commits, 'other', 'c3'), false);
  assert.equal(formatMergeConflicts([
    { id: '1', kind: 'book-field', location: 'A', path: ['a'], label: 'A', localSummary: '1', remoteSummary: '2', winner: 'remote' },
    { id: '2', kind: 'book-field', location: 'B', path: ['b'], label: 'B', localSummary: '1', remoteSummary: '2', winner: 'remote' },
    { id: '3', kind: 'book-field', location: 'C', path: ['c'], label: 'C', localSummary: '1', remoteSummary: '2', winner: 'remote' },
    { id: '4', kind: 'book-field', location: 'D', path: ['d'], label: 'D', localSummary: '1', remoteSummary: '2', winner: 'remote' },
  ], 2), 'A; B; and 2 more');
});

test('per-conflict choices resolve each collision individually and switching templates falls back to conflict copy', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);
  ((local.project.spreads as Record<string, unknown>[])[0].elements as Record<string, { params: Record<string, unknown> }>).map.params.zoom = 8.35;
  (local.photos.p1 as Record<string, unknown>).caption = 'Local Lisbon';
  ((remote.project.spreads as Record<string, unknown>[])[0].elements as Record<string, { params: Record<string, unknown> }>).map.params.zoom = 7.45;
  (remote.photos.p1 as Record<string, unknown>).caption = 'Remote Lisbon';

  const preview = mergeBookStates({ base, local, remote });
  assert.equal(preview.ok, true);
  if (!preview.ok) return;
  assert.equal(preview.conflicts.length, 2);
  const zoomConflict = preview.conflicts.find((c) => c.path.includes('zoom'))!;
  const captionConflict = preview.conflicts.find((c) => c.path.includes('caption'))!;
  assert.equal(zoomConflict.localSummary, '8.35');
  assert.equal(zoomConflict.remoteSummary, '7.45');

  // Choose local for zoom, remote for caption.
  const resolved = mergeBookStates({ base, local, remote, choices: { byId: { [zoomConflict.id]: 'local', [captionConflict.id]: 'remote' } } });
  assert.equal(resolved.ok, true);
  if (!resolved.ok) return;
  assert.equal(resolved.project.spreads[0].elements.map.params.zoom, 8.35);
  assert.equal(resolved.photos.p1.caption, 'Remote Lisbon');

  // Switching to a different template ID is treated as a structural change and falls back to conflict copy.
  const switched = structuredClone(base);
  (switched.project.template as Record<string, unknown>).id = 'other-template';
  const fallback = mergeBookStates({ base, local: switched, remote });
  assert.equal(fallback.ok, false);
});

test('delete-vs-edit and restore conflicts have distinct IDs and honour choosing Removed without duplicates', () => {
  const base = baseState();
  const local = structuredClone(base);
  const remote = structuredClone(base);

  // Case 1: Local deletes p2 (and clears its box), remote edits p2 caption AND places p2 in a new spread.
  delete local.photos.p2;
  (local.project.spreads as Record<string, unknown>[])[1].boxes = {};
  (remote.photos.p2 as Record<string, unknown>).caption = 'Edited caption';
  (remote.project.spreads as Record<string, unknown>[]).push({
    id: 'extra',
    definition: 'script',
    params: {},
    boxes: { a: { photo: 'p2', params: {} } },
    elements: {},
  });

  const first = mergeBookStates({ base, local, remote });
  assert.equal(first.ok, true);
  if (!first.ok) return;
  const photoConflict = first.conflicts.find((c) => c.kind === 'photo');
  assert.ok(photoConflict);
  assert.equal(new Set(first.conflicts.map((c) => c.id)).size, first.conflicts.length, 'no duplicate IDs');

  const removed = mergeBookStates({ base, local, remote, choices: { defaultSide: 'remote', byId: { [photoConflict.id]: 'local' } } });
  assert.equal(removed.ok, true);
  if (!removed.ok) return;
  assert.equal(removed.photos.p2, undefined, 'choosing Removed actually removes the photo');
  const extraSpread = removed.project.spreads.find((s) => s.id === 'extra')!;
  assert.equal((extraSpread.boxes as Record<string, { photo?: string }>).a.photo, undefined, 'dangling photo ref is cleared');
  assert.equal(new Set(removed.conflicts.map((c) => c.id)).size, removed.conflicts.length, 'no duplicate conflict IDs after choosing Removed');
  assert.equal(removed.conflicts.filter((c) => c.kind === 'photo').length, 1);

  // Case 2: Pure delete-vs-use (remote does NOT edit p2 metadata, only places p2) uses distinct `referenced` ID and honours Removed.
  const remoteUseOnly = structuredClone(base);
  (remoteUseOnly.project.spreads as Record<string, unknown>[]).push({
    id: 'extra',
    definition: 'script',
    params: {},
    boxes: { a: { photo: 'p2', params: {} } },
    elements: {},
  });
  const useFirst = mergeBookStates({ base, local, remote: remoteUseOnly });
  assert.equal(useFirst.ok, true);
  if (!useFirst.ok) return;
  const restoreConflict = useFirst.conflicts.find((c) => c.kind === 'photo');
  assert.ok(restoreConflict);
  assert.equal(restoreConflict.id, 'photo:photos/p2/referenced');
  assert.ok(useFirst.photos.p2, 'default keeps referenced photo');

  const useRemoved = mergeBookStates({ base, local, remote: remoteUseOnly, choices: { defaultSide: 'remote', byId: { [restoreConflict.id]: 'local' } } });
  assert.equal(useRemoved.ok, true);
  if (!useRemoved.ok) return;
  assert.equal(useRemoved.photos.p2, undefined, 'choosing Removed on restore conflict removes the photo');
  assert.equal((useRemoved.project.spreads.find((s) => s.id === 'extra')!.boxes as Record<string, { photo?: string }>).a.photo, undefined);
});

test('choosing Removed for a photo the other Mac placed takes its crop, turn and mirror with it, and the content it set aside', () => {
  const base = baseState();
  const local = structuredClone(base);
  delete local.photos.p2;
  (local.project.spreads as Record<string, unknown>[])[1].boxes = {};
  const remote = structuredClone(base);
  // The other Mac places p2 turned, mirrored and cropped, and has it set aside on another spread too.
  (remote.project.spreads as Record<string, unknown>[]).push({
    id: 'extra',
    definition: 'script',
    params: {},
    boxes: { a: { photo: 'p2', crops: { script: { centerX: 0.4, centerY: 0.5, zoom: 2 } }, focus: { centerX: 0.4, centerY: 0.5 }, rotation: 90, mirror: true, params: {} } },
    elements: {},
    displaced: [{ from: 'spread', box: 'old', state: { photo: 'p2', rotation: 180, params: {} } }, { from: 'spread', box: 'kept', state: { photo: 'p1', params: {} } }],
  });
  const first = mergeBookStates({ base, local, remote });
  assert.equal(first.ok, true);
  if (!first.ok) return;
  const conflict = first.conflicts.find((c) => c.kind === 'photo');
  assert.ok(conflict);
  const removed = mergeBookStates({ base, local, remote, choices: { defaultSide: 'remote', byId: { [conflict.id]: 'local' } } });
  assert.equal(removed.ok, true, removed.ok ? '' : removed.reason);
  if (!removed.ok) return;
  assert.equal(removed.photos.p2, undefined);
  const extra = removed.project.spreads.find((s) => s.id === 'extra')!;
  assert.deepEqual((extra.boxes as Record<string, unknown>).a, { params: {} }, 'nothing of the photo stays in its box');
  assert.deepEqual(extra.displaced, [{ from: 'spread', box: 'kept', state: { photo: 'p1', params: {} } }], 'only content that is still there stays set aside');
});

test('mergeBookStates keeps edited Markdown frontmatter when the other Mac removes it', () => {
  const base = baseState();
  const baseMd = '---\ntitle: Arrival\n---\nLine 1\n';
  const localMd = '---\ntitle: Arrival in Lisbon\n---\nLine 1\nLocal line\n';
  const remoteMd = 'Line 1\nRemote line\n';
  base.content['texts/intro.md'] = sha(baseMd);
  const local = structuredClone(base);
  const remote = structuredClone(base);
  local.content['texts/intro.md'] = sha(localMd);
  remote.content['texts/intro.md'] = sha(remoteMd);

  const merged = mergeBookStates({
    base,
    local,
    remote,
    texts: { 'texts/intro.md': { base: baseMd, local: localMd, remote: remoteMd } },
    prefer: 'remote',
  });
  assert.equal(merged.ok, true);
  if (!merged.ok) return;
  const entry = merged.content['texts/intro.md'];
  assert.equal(entry.source, 'merged');
  if (entry.source !== 'merged') return;
  assert.match(entry.text, /title: Arrival in Lisbon/, 'local edited frontmatter is preserved even when prefer is remote');
  const fmConflict = merged.conflicts.find((c) => c.path.includes('frontmatter'));
  assert.ok(fmConflict);
  assert.equal(fmConflict.winner, 'local');

  // Explicit choice can still choose to remove frontmatter.
  const removed = mergeBookStates({
    base,
    local,
    remote,
    texts: { 'texts/intro.md': { base: baseMd, local: localMd, remote: remoteMd } },
    choices: { defaultSide: 'remote', byId: { [fmConflict.id]: 'remote' } },
  });
  assert.equal(removed.ok, true);
  if (!removed.ok) return;
  const removedEntry = removed.content['texts/intro.md'];
  assert.equal(removedEntry.source, 'merged');
  if (removedEntry.source !== 'merged') return;
  assert.doesNotMatch(removedEntry.text, /Arrival in Lisbon/);
});

test('findCommonAncestor finds the nearest common ancestor across linear, forked and diamond graphs', () => {
  const c = (commitId: string, parents: string[], createdAt: string) => ({ commitId, parents, createdAt });
  const commits = [
    c('root', [], '2026-12-07T18:00:00.000Z'),
    c('a1', ['root'], '2026-12-07T19:00:00.000Z'),
    c('b1', ['root'], '2026-12-07T19:01:00.000Z'),
    c('m1', ['a1', 'b1'], '2026-12-07T20:00:00.000Z'),
    c('a2', ['m1'], '2026-12-07T21:00:00.000Z'),
    c('b2', ['m1'], '2026-12-07T21:00:03.000Z'),
    c('orphan', [], '2026-12-07T22:00:00.000Z'),
  ];
  assert.equal(findCommonAncestor(commits, 'a1', 'b1')?.commitId, 'root');
  assert.equal(findCommonAncestor(commits, 'a2', 'b2')?.commitId, 'm1');
  assert.equal(findCommonAncestor(commits, 'a2', 'm1')?.commitId, 'm1');
  assert.equal(findCommonAncestor(commits, 'a2', 'orphan'), undefined);

  // Uneven history: a -> X (1 step), b -> c1 -> c2 -> c3 -> c4 -> X (5 steps), and b -> Y where X -> Y.
  // Y has smaller max-distance (2 vs 5), but Y is an ancestor of X so X is the true closest common ancestor.
  const uneven = [
    c('Y', [], '2026-12-07T10:00:00.000Z'),
    c('X', ['Y'], '2026-12-07T11:00:00.000Z'),
    c('a', ['X'], '2026-12-07T12:00:00.000Z'),
    c('c4', ['X'], '2026-12-07T12:01:00.000Z'),
    c('c3', ['c4'], '2026-12-07T12:02:00.000Z'),
    c('c2', ['c3'], '2026-12-07T12:03:00.000Z'),
    c('c1', ['c2'], '2026-12-07T12:04:00.000Z'),
    c('b', ['c1', 'Y'], '2026-12-07T12:05:00.000Z'),
  ];
  assert.equal(findCommonAncestor(uneven, 'a', 'b')?.commitId, 'X');
});

