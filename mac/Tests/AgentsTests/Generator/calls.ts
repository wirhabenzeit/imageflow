import type { McpToolName } from '../../../../src/mcp-contract';

// The calls the cases start from. `vary` names the part whose every value is then changed; [] is all of it.

type Call = { args: unknown; vary?: (string | number)[] };
const book = 'book-1', expectedRevision = 'a1'.repeat(32), idempotencyKey = 'key-1';
const varied = (args: unknown, vary: (string | number)[] = []): Call => ({ args, vary });
const plain = (...args: unknown[]): Call[] => args.map((item) => ({ args: item }));

const inspect = (request: object) => ({ project: book, ...request });
const check = (request: object) => ({ project: book, ...request });
const preview = (target: unknown, more: object = {}) => check({ preview: { target, ...more } });
const apply = (...operations: unknown[]) => ({ project: book, expectedRevision, idempotencyKey, label: 'Change', operations });
const draft = (...operations: unknown[]) => check({ expectedRevision, draft: { operations } });
const imports = (request: object) => ({ project: book, expectedRevision, idempotencyKey, paths: ['inbox/a.jpg'], ...request });

const title = { op: 'set_title', title: 'Summer' };
const operations: object[] = [
  { op: 'select_format', format: 'square' },
  { op: 'set_parameter', scope: 'box', spread: 'one', page: 'left', owner: 'hero', key: 'frame', value: [{ id: 'a', wide: true, size: 2 }] },
  { op: 'set_parameter', scope: 'document', key: 'accent', value: 'red' },
  { op: 'reset_parameter', scope: 'cover', cover: true, key: 'accent' },
  { op: 'insert_list_item', scope: 'spread', spread: 'one', key: 'stops', item: { name: 'Bern', open: true }, after: null },
  { op: 'update_list_item', scope: 'element', cover: true, owner: 'map', key: 'stops', id: 'a', values: { name: 'Bern' } },
  { op: 'remove_list_item', scope: 'document', key: 'stops', id: 'a' },
  { op: 'move_list_item', scope: 'document', key: 'stops', id: 'a', after: 'b' },
  { op: 'insert_spread', definition: 'grid', ref: 'new', after: 'one', params: { gap: 2 },
    boxes: { hero: { photo: 'p1', params: { frame: 'thin' }, crops: { grid: { centerX: 0.5, centerY: 0.5, zoom: 1 } }, focus: { centerX: 0, centerY: 1 } } }, elements: { map: { params: { zoom: 3 } } } },
  { op: 'insert_page_pair', pages: { left: { definition: 'photo', boxes: { hero: { text: 't1' } } }, right: {} } },
  { op: 'clear_page', spread: 'one', page: 'left' },
  { op: 'swap_pages', spread: '$new' },
  { op: 'duplicate_spread', spread: 'one', ref: 'copy', after: '$new' },
  { op: 'move_spread', spread: 'one', after: null },
  { op: 'remove_spread', spread: 'one' },
  { op: 'switch_layout', spread: 'one', page: 'right', definition: 'grid' },
  { op: 'assign_source', spread: 'one', box: 'hero', kind: 'photo', source: 'p1' },
  { op: 'replace_source', source: 'p1', with: 'p2' },
  { op: 'remove_sources', kind: 'file', sources: ['f1', 'f2'] },
  { op: 'clear_box', cover: true, box: 'hero' },
  { op: 'place_kept', spread: 'one', item: { location: 'left', box: 'hero', source: 'p1', displaced: 0 }, to: { page: 'left', box: 'hero' }, swap: true },
  { op: 'discard_kept', cover: true, item: { location: 'spread', box: 'hero', source: 'p1' } },
  { op: 'swap_content', from: { spread: 'one', box: 'hero' }, to: { cover: true, box: 'hero' } },
  { op: 'set_crop', spread: 'one', box: 'hero', centerX: 0.25, centerY: 0.75, zoom: 2, rotation: 90, mirror: false },
  { op: 'add_set_items', spread: 'one', box: 'set', sources: ['p1'], before: 'k1' },
  { op: 'remove_set_item', spread: 'one', box: 'set', item: 'k1' },
  { op: 'move_set_item', spread: 'one', page: 'left', box: 'set', item: 'k1', before: null },
  { op: 'set_photo_metadata', photo: 'p1', values: { title: 'Lake', caption: null } },
];

const long = (text: string, times: number) => text.repeat(times);
const sheets = (count: number) => Array.from({ length: count }, () => 'one');

export const calls: Record<McpToolName, Call[]> = {
  list_books: [varied({}), ...plain({ project: book }, { a: 1, b: 2, 10: 3, 9: 4 }, [], 'x', null)],
  get_authoring_context: [
    varied({ project: book, docs: ['authoring-workflow', 'boxes-and-elements'], includeExamples: ['map-book'], includeSource: ['template/index.tsx', 'texts/a.md'], includeTemplate: true }),
    ...plain({ project: book }, { project: book, includeExamples: true }, { project: book, includeExamples: ['Map'] }, { project: book, includeExamples: ['a', 1] },
      ...['template', 'template/', 'template//a', 'template/./a', 'template/../a', '/template/a', 'inbox/a', 'template\\a', 'template/a\0', 'template/a\\b', 'TEXTS/a', 'texts/é'].map((path) => ({ project: book, includeSource: [path] })),
      { project: book, includeSource: ['template/' + long('a', 503)] }, { project: book, includeSource: ['template/' + long('a', 504)] }, { project: book, includeSource: sheets(9) },
      { project: long('😀', 128) }, { project: long('😀', 129) }, { project: book, docs: Array.from({ length: 13 }, () => 'package') },
      { project: 1, docs: 2, includeExamples: 3, includeSource: 4, includeTemplate: 5, more: 6 }, { docs: ['x', 'y', 'z', 'package', 'w', 'v'] }),
  ],
  inspect_book: [
    varied({ project: book, view: 'sources', offset: 10, limit: 20, kind: 'photo', photos: ['p1', 'p2'], unplaced: true, captured: { from: '2026-07-12', to: '2026-07-12T13:30' }, sheet: { columns: 4, maxEdge: 800, format: 'png' } }),
    varied({ project: book, view: 'elements', spread: 'one', page: 'left', box: 'hero' }),
    ...plain(inspect({ view: 'summary' }), inspect({ view: 'elements', cover: true, element: 'title' }), inspect({ view: 'spreads', kind: 'photo' }),
      ...['photos', 'unplaced', 'captured', 'sheet'].flatMap((option) => {
        const value = { photos: ['p1'], unplaced: true, captured: { from: '2026' }, sheet: {} }[option];
        return [inspect({ view: 'sources', [option]: value }), inspect({ view: 'spreads', [option]: value }), inspect({ view: 'sources', kind: 'text', [option]: value })];
      }),
      inspect({ view: 'sources', sheet: {}, limit: 48 }), inspect({ view: 'sources', sheet: {}, limit: 49 }), inspect({ view: 'sources', sheet: {}, limit: 0 }), inspect({ view: 'sources', photos: sheets(49) }),
      inspect({ view: 'spreads', page: 'left' }), inspect({ view: 'elements' }), inspect({ view: 'elements', cover: true, spread: 'one' }), inspect({ view: 'elements', cover: true, page: 'left' }),
      inspect({ view: 'cover', cover: true }), inspect({ view: 'cover', box: 'a' }), inspect({ view: 'cover', element: 'a' }), inspect({ view: 'elements', spread: 'one', box: 'a', element: 'b' }),
      inspect({ view: 'spreads', kind: 'text', photos: ['p1'], page: 'left', cover: true, box: 'a', element: 'b' }), inspect({ view: 'spreads', page: 'left', later: 1 }),
      ...['2026', '2026-07', '2026-7', '2026-07-12T', '2026-07-12T13', '2026-07-12T13:30:59', '2026-07-12T13:30:59Z', '2026-07-12\n', '٢٠٢٦', '2026-07-12 13:30'].map((from) => inspect({ view: 'sources', captured: { from } })),
      inspect({ view: 'sources', captured: {} }), inspect({ view: 'sources', sheet: { columns: 9, maxEdge: 399, format: 'gif' } })),
  ],
  check_book: [
    varied({ project: book, includeTemplate: true, include: ['units', 'flow'], expectedRevision, preview: { target: { spread: 'one', side: 'left' }, bounds: 'bleed', maxEdge: 500, format: 'jpeg', guides: true, labels: false },
      inspect: { spread: 'one', page: 'left', box: 'hero', offset: 1, limit: 5 }, typescript: true, draft: { operations: [title] } }),
    varied({ project: book, fixtures: { layouts: ['grid'], formats: ['square'], cases: ['typical', 'long-text'], params: { edge: 'bleed', size: 2 }, document: { dark: true }, preview: { printFormat: 'square', cells: [{ layout: 'grid', case: 'empty' }], columns: 2, bounds: 'bleed', maxEdge: 600, format: 'jpeg', guides: true, labels: true } } }, ['fixtures']),
    varied({ project: book, fixtures: { cases: ['empty'], cover: { layout: 'plain', pages: 40, format: 'square' } } }, ['fixtures', 'cover']),
    ...[{ page: 3 }, { cover: true, box: 'hero', paddingMm: 3 }, { spread: 'one', page: 'left', box: 'hero', paddingMm: 0 }, { spread: 'one', element: 'map' },
      { spread: 'one', page: 'right', picker: true, family: 'grids', current: 'grid', choose: 'Two' }, { spreads: ['one', 'two'], columns: 2 }].map((target) => varied(check({ expectedRevision, preview: { target } }), ['preview', 'target'])),
    varied(check({ inspect: { cover: true, element: 'map' } }), ['inspect']),
    varied(draft(title, { op: 'assign_source', spread: 'one', box: 'hero', kind: 'photo', source: 'p1' }), ['draft']),
    ...plain(check({}), check({ cover: true }), check({ include: ['units', 'flow', 'anchors', 'occurrences', 'units'] }), check({ expectedRevision: 'A1'.repeat(32) }), check({ expectedRevision: expectedRevision + '\n' }),
      // Targets that fit no shape, one shape's keys, or several.
      ...[{}, { cover: true }, { cover: false }, { spread: 'bad id!' }, { spread: '$bad id!' }, { spread: 'one', box: 'b', page: 'top' }, { foo: 1 }, { spread: 'one', box: 'b', element: 'c' }, { cover: true, box: 'a', element: 'b' }, { cover: true, spread: 'one' },
        { spread: 'one', page: 'left' }, { page: 0 }, { page: 1.5 }, { page: 2 }, { page: 1e300 }, { spreads: [] }, { spreads: sheets(12) }, { spreads: sheets(13) }, { spreads: ['one', 'bad id!', 3] }, { spreads: ['one'], columns: 5 }, { spread: 'one', picker: false },
        { spread: 'one', picker: true, choose: long('x', 201) }, { spread: 'one', box: 'hero', paddingMm: 21 }, { spread: 'one', box: long('b', 257) }, { spread: 1, side: 2 }, { spread: 'one', later: 1 }, { spread: 'toString' }, 'one', 3, null, ['one']].map((target) => preview(target)),
      preview({ spreads: ['one'] }, { maxEdge: 127 }), preview({ spreads: ['one'] }, { maxEdge: 128 }), preview({ spread: 'one' }, { maxEdge: 1 }), preview({ spread: 'one' }, { maxEdge: 1601 }),
      // What belongs in the target, beside it.
      preview({ spreads: ['one'] }, { columns: 3 }), preview({ spread: 'one' }, { page: 'left', box: 'a', later: 1 }), check({ preview: { spread: 'one' } }), check({ preview: {} }), check({ preview: { target: { foo: 1 }, columns: 2 }, later: 1 }),
      check({ fixtures: { preview: { spread: 'one' } } }),
      check({ fixtures: {}, cover: true }), check({ fixtures: {}, preview: { target: { cover: true } } }), check({ fixtures: {}, inspect: { spread: 'one' } }), check({ fixtures: {}, draft: { operations: [title] } }),
      check({ fixtures: { formats: 'all' } }), check({ fixtures: { formats: 'some' } }), check({ fixtures: { formats: [] } }), check({ fixtures: { formats: ['a', 'b', 'c', 'd', 'e'] } }), check({ fixtures: { params: { a: long('x', 1000) } } }), check({ fixtures: { params: { a: long('x', 1001), 'b c': 1 } } }),
      ...[{ layouts: ['a'] }, { formats: 'all' }, { preview: {} }].map((more) => check({ fixtures: { cover: { layout: 'plain', pages: 0 }, ...more } })), check({ fixtures: { layouts: ['no id!'] } }), check({ fixtures: { layouts: [long('a', 129)] } }),
      check({ draft: { operations: [title] } }), preview({ spread: '$new' }), preview({ spreads: ['one', '$new'] }), preview({ spread: '$new', box: 'a', page: 'left' }), check({ inspect: { spread: '$new' } }), check({ expectedRevision, preview: { target: { spread: '$new' } }, inspect: { spread: '$new' }, draft: { operations: [title] } }),
      check({ inspect: {} }), check({ inspect: { cover: true, spread: 'one' } }), check({ inspect: { spread: 'one', box: 'a', element: 'b' } }), check({ inspect: { spread: 'one', box: long('b', 257) } }), check({ inspect: { spread: 'one', box: 'no id!' } }),
      check({ later: 1, project: '', include: ['x'], typescript: 1, cover: false, includeTemplate: 'yes' })),
  ],
  apply_book_changes: [
    varied({ ...apply(title), dryRun: true }),
    ...operations.map((operation) => varied(apply(operation), ['operations', 0])),
    ...plain(apply(...operations), apply(...Array.from({ length: 100 }, () => title)), apply(...Array.from({ length: 101 }, () => title)), { ...apply(title), label: '\u00a0 Name\u2003\ufeff' }, { ...apply(title), label: long(' ', 5) },
      { ...apply(title), label: ' ' + long('é', 120) }, { ...apply(title), label: long('é', 121) }, { ...apply(title), idempotencyKey: 'ä' }, { ...apply(title), idempotencyKey: 'key\n' }, { ...apply(title), expectedRevision: 'r1' },
      apply({ op: 'set_titel', title: 'x' }), apply({ title: 'x' }), apply({ op: ['set_title'] }), apply({ op: 'constructor' }), apply('set_title', null, 3, [], {}, title), apply({ op: 'set_title', title: '   ' }, { op: 'set_title', title: 7 }),
      // The rules of a target.
      ...[{ scope: 'document', spread: 'one' }, { scope: 'document', cover: true }, { scope: 'document', owner: 'a' }, { scope: 'document', page: 'left' }, { scope: 'cover' }, { scope: 'cover', spread: 'one' }, { scope: 'cover', cover: true, owner: 'a' }, { scope: 'spread' },
        { scope: 'spread', spread: 'one', page: 'left' }, { scope: 'spread', cover: true }, { scope: 'spread', spread: 'one', owner: 'a' }, { scope: 'box', spread: 'one' }, { scope: 'box', owner: 'a' }, { scope: 'element', cover: true, page: 'left', owner: 'a' }].map((target) => apply({ op: 'reset_parameter', key: 'accent', ...target })),
      apply({ op: 'clear_box', box: 'a' }), apply({ op: 'clear_box', box: 'a', cover: true, spread: 'one' }), apply({ op: 'clear_box', box: 'a', page: 'left' }), apply({ op: 'swap_content', from: { box: 'a' }, to: { box: 'b', cover: true, page: 'left' } }),
      apply({ op: 'place_kept', cover: true, item: { location: 'spread', box: 'a', source: 'p' }, to: { page: 'left', box: 'a' } }), apply({ op: 'place_kept', item: { location: 'spread', box: 'a', source: 'p' }, to: { page: 'left', box: 'a' } }),
      apply({ op: 'insert_page_pair', pages: {} }), apply({ op: 'insert_page_pair', pages: { left: {}, middle: {} } }),
      ...[{ photo: 'p', text: 't' }, { crops: {} }, { focus: { centerX: 0, centerY: 0 } }, { text: 't', focus: { centerX: 0, centerY: 0 } }, { photo: 'p', crops: { 'no id!': {} } }, {}].map((box) => apply({ op: 'insert_spread', definition: 'grid', boxes: { hero: box } })),
      apply({ op: 'insert_spread', definition: 'grid', params: { 'no id!': 1, toString: 2, [long('k', 257)]: 3, fine: null }, boxes: { 2: {}, 1: {}, b: {}, a: {} } }), apply({ op: 'insert_spread', definition: '!' + long('a', 256) }),
      apply({ op: 'set_photo_metadata', photo: 'p1', values: { ['very ' + long('long ', 40)]: 1 } }), apply({ op: 'set_photo_metadata', photo: 'p1', values: Object.fromEntries(Array.from({ length: 60 }, (_, at) => ['unknown' + at, at])) }),
      apply({ op: 'set_crop', spread: 'one', box: 'hero', centerX: 0, centerY: 1, zoom: 20.5, rotation: 45 }), apply({ op: 'set_crop', spread: 'one', box: 'hero', centerX: 0, centerY: 1, zoom: 20, rotation: 0 }), apply({ op: 'remove_sources', kind: 'photo', sources: sheets(1001) }),
      ...['one', '$', '$$one', '$no id!', 'x'.repeat(256), 'x'.repeat(257), '$' + 'x'.repeat(256), '$constructor', '__proto__', '😀one'].map((spread) => apply({ op: 'remove_spread', spread }))),
  ],
  list_book_checkpoints: [
    varied({ project: book, idempotencyKey, cursor: '0b1c2d3e-4f50-4a6b-8c7d-9e0f1a2b3c4d', limit: 5, include: ['changes'] }),
    ...plain({ project: book }, { project: book, include: ['changes', 'changes'] }, { project: book, include: ['counts'] }, { project: book, limit: 100 },
      ...['00000000-0000-0000-0000-000000000000', 'FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF', '0b1c2d3e-4f50-9a6b-8c7d-9e0f1a2b3c4d', '0B1C2D3E-4F50-4A6B-8C7D-9E0F1A2B3C4D', '0b1c2d3e4f504a6b8c7d9e0f1a2b3c4d'].map((cursor) => ({ project: book, cursor }))),
  ],
  rebuild_dependencies: [varied({ project: book })],
  list_library_templates: [varied({})],
  read_library_template: [varied({ template: 'starter', path: 'index.tsx', project: book }), ...plain({ template: 'starter' }, { template: '-a' }, { template: 'a'.repeat(128) }, { template: 'starter', path: long('p', 513) })],
  save_template_to_library: [varied({ project: book, replaceHash: expectedRevision }), ...plain({ project: book }, { project: book, replaceHash: 'x' })],
  import_sources: [varied(imports({ kind: 'photo' })), varied(imports({ kind: 'file', paths: ['inbox/a.gpx', 'inbox/b/c.gpx'], accept: ['.gpx', '.csv'] })),
    ...plain(imports({ kind: 'markdown' }), imports({ kind: 'file' }), imports({ kind: 'photo', accept: ['.jpg'] }), imports({ kind: 'file', accept: ['gpx'] }), imports({ kind: 'file', accept: ['.GPX', '.' + 'a'.repeat(11)] }), imports({ kind: 'photo', paths: ['a.jpg', 'template/a.jpg', 'inbox/../a.jpg'] }),
      imports({ kind: 'photo', paths: Array.from({ length: 21 }, () => 'inbox/a.jpg') }))],
  rename_source: [varied({ project: book, expectedRevision, idempotencyKey, source: 't1', name: ' New name.md ' }), ...plain({ project: book, expectedRevision, idempotencyKey, source: 't1', name: long('n', 201) })],
  resolve_sync_conflicts: [varied({ project: book, defaultSide: 'local', choices: { 'spread:one': 'local', b: 'remote' }, keepBackup: true, dryRun: true }),
    ...plain({ project: book }, { project: book, choices: { '': 'local', [long('c', 257)]: 'remote', ok: 'mine', 12: 'local', 3: 'remote' } }, { project: book, choices: { 12: 'local', b: 'remote', 3: 'remote' } })],
};

/** Calls as JSON texts, for what a value of JavaScript would not keep: numbers beyond a double, keys that come twice, `__proto__`. */
export const texts: Partial<Record<McpToolName, string[]>> = {
  list_books: ['{"__proto__":1}'],
  inspect_book: ['{"project":"p","view":"summary","offset":1e999}', '{"project":-1e999,"view":"summary","view":"cover"}', '{"project":"p","view":"summary","offset":-0}', '{"project":"p","view":"summary","offset":9007199254740993}', '{"project":"p","view":"summary","offset":-9007199254740993}'],
  apply_book_changes: ['{"project":"p","expectedRevision":"' + expectedRevision + '","idempotencyKey":"k","label":"\\ud83d\\ude00","operations":[{"op":"insert_spread","definition":"grid","params":{"__proto__":1,"a":2},"boxes":{"__proto__":{}}}]}',
    '{"project":"p","expectedRevision":"' + expectedRevision + '","idempotencyKey":"k","label":"l","operations":[{"op":"set_parameter","scope":"document","key":"k","value":[{"id":"a","__proto__":{}}]}],"__proto__":{}}',
    '{"project":"p","expectedRevision":"' + expectedRevision + '","idempotencyKey":"k","label":"l","operations":[{"op":"set_parameter","scope":"document","key":"k","value":1e999}]}'],
  resolve_sync_conflicts: ['{"project":"p","choices":{"__proto__":"neither","a":"local"}}'],
};
