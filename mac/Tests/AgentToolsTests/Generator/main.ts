// Calls of `apply_book_changes` and `list_book_checkpoints`, one after another (calls.ts). Those of `import_sources` and `rename_source` are in sources.ts, those of
// `resolve_sync_conflicts` in sync.ts, those that only read in inspect.ts.
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { requestFingerprint } from '../../../../desktop/authoring-service';
import { configurePersistence } from '../../../../desktop/persistence';
import type { Json } from '../../BookCoreTests/Generator/shared';
import { recordCalls } from './calls';
import { inspectFixtures } from './inspect';
import { sourceCalls } from './sources';
import { syncCalls } from './sync';

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-agent-cases-')));
try {
  configurePersistence(join(work, 'state'));
  const book = await recordCalls(await within('calls')), { starter, steps, revision, apply, list } = book;
  const start = await revision(), title = [{ op: 'set_title', title: 'By an agent' }];
  const spreads: Json[] = JSON.parse(starter.project).spreads, photos = Object.keys(JSON.parse(starter.photos));
  const layouts: Json = starter.template.spreads, wide = Object.keys(layouts).find((id) => layouts[id].span === 'spread' && Object.values<Json>(layouts[id].boxes).some((box) => box.type === 'photo'))!;
  const box = Object.entries<Json>(layouts[wide].boxes).find(([, one]) => one.type === 'photo')![0];

  await list('no history yet');
  await apply('a dry run', 'plan', start, title, { dryRun: true });
  await apply('a title', 'title', start, title);
  await apply('sent again', 'title', start, title);
  await apply('the same key for something else', 'title', start, [{ op: 'set_title', title: 'Another' }]);
  await apply('chosen against an older book', 'stale', start, [{ op: 'set_title', title: 'Too late' }]);
  await apply('chosen against no known book', 'unknown', '0'.repeat(64), [{ op: 'set_title', title: 'Too late' }]);
  await apply('a dry run against an older book', 'stale', start, [{ op: 'set_title', title: 'Just asking' }], { dryRun: true });
  await apply('a new spread that later operations name', 'spread', await revision(), [
    { op: 'insert_spread', definition: wide, after: spreads[1].id, ref: 'wide' }, { op: 'assign_source', spread: '$wide', box, kind: 'photo', source: photos[0] },
    { op: 'set_crop', spread: '$wide', box, centerX: 0.4, centerY: 0.5, zoom: 1.2 }]);
  await apply('a spread that is not there, second in the batch', 'missing', await revision(), [...title, { op: 'remove_spread', spread: 'nowhere' }]);
  await apply('the same in a dry run', 'missing', await revision(), [...title, { op: 'remove_spread', spread: 'nowhere' }], { dryRun: true });
  await apply('nothing to change', 'same', await revision(), title);
  await apply('half of it is so already', 'half', await revision(), [...title, { op: 'set_photo_metadata', photo: photos[0], values: { caption: 'From an agent' } }]);
  await apply('spreads in another order', 'move', await revision(), [{ op: 'move_spread', spread: spreads[3].id, after: spreads[4].id }]);
  await list('the newest two', { limit: 2 });
  const cursor = steps.at(-1).result.nextCursor;
  await list('those after them, with their changes', { limit: 2, cursor, include: ['changes'] });
  await list('one key', { idempotencyKey: 'spread' });
  await list('a key without a save', { idempotencyKey: 'missing' });
  await list('a cursor that is gone', { cursor: '00000000-0000-4000-8000-000000000000' });
  await book.undo('the user takes it back');
  await list('Undo is a save of the app', { limit: 1 });

  await book.reopen('closed and opened again');
  await apply('a request of the time before', 'spread', steps.find((one) => one.args?.idempotencyKey === 'spread').args.expectedRevision, steps.find((one) => one.args?.idempotencyKey === 'spread').args.operations);
  await apply('its key for something else', 'spread', await revision(), title);
  await book.reopen('changed while it was closed', ['By an agent', 'By hand']);
  await list('a change from outside', { limit: 1 });
  await apply('an edit after it', 'after', await revision(), [{ op: 'set_title', title: 'After that' }]);
  await list('which it says', { limit: 1 });
  await book.close();

  const requests = [
    { expectedRevision: 'a'.repeat(64), label: 'Plain', operations: title },
    { operations: [{ value: { z: 1, '10': 1.5, '9': [true, null], 'é': '😀 “q” \u2028 \\ "', Z: -0, a: 1e21 }, op: 'set_parameter', key: 'k' }], label: 'Order of keys', expectedRevision: 'b'.repeat(64) },
  ];
  const fingerprints = requests.map((args) => ({ args, fingerprint: requestFingerprint('apply_book_changes', { ...args, project: 'p', idempotencyKey: 'k', dryRun: false }) }));
  const text = JSON.stringify({ project: starter.project, photos: starter.photos, template: starter.template, steps, fingerprints }, null, 1) + '\n';
  for (const [name, content] of Object.entries({ 'calls.json': text, 'sources.json': await sourceCalls(await within('sources')), 'sync.json': await syncCalls(await within('sync')), ...await inspectFixtures() })) {
    const file = 'mac/Tests/AgentToolsTests/Fixtures/' + name;
    if (process.argv.includes('--check')) {
      if (await readFile(file, 'utf8').catch(() => '') !== content) throw new Error(file + ' is out of date. Run `node mac/Tests/AgentToolsTests/Generator/generate.mjs` and commit the result.');
    } else await writeFile(file, content);
    console.log(name + ': ' + Buffer.byteLength(content) + ' bytes');
  }
} finally { await rm(work, { recursive: true, force: true }); }

async function within(name: string) { const folder = join(work, name); await mkdir(folder); return folder; }
