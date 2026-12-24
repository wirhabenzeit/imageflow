// Runs calls of `apply_book_changes` and `list_book_checkpoints` one after another against the Electron app's service (desktop/authoring-service.ts), on a copy of the
// starter book. Only the check of the book is made up: it answers with the template's declarations. What differs in every run gets names, by the order in which it
// first occurs: revisions, fingerprints (h1, …), ids (u1, …) and times. The calls use these names too. The calls that only read are in inspect.ts.
import { cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { authoringErrorResult } from '../../../../desktop/authoring-errors';
import { createAuthoringService, requestFingerprint } from '../../../../desktop/authoring-service';
import { configurePersistence } from '../../../../desktop/persistence';
import { loadProject } from '../../../../desktop/project';
import { ProjectSession } from '../../../../desktop/project-session';
import { parseMcpArguments } from '../../../../src/mcp-contract';
import type { McpToolName } from '../../../../src/mcp-contract';
import { readBook } from '../../BookCoreTests/Generator/shared';
import type { Json } from '../../BookCoreTests/Generator/shared';
import { inspectFixtures } from './inspect';

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-agent-cases-')));
try {
  const folder = join(work, 'book'), cache = join(work, 'cache');
  configurePersistence(join(work, 'state'));
  const starter = await readBook('starter', 'sample/starter');
  await cp('sample/starter', folder, { recursive: true });
  await cp('sample/shared/photos', join(folder, 'photos'), { recursive: true });
  await rm(join(folder, 'template'), { recursive: true });
  await mkdir(join(folder, 'template'));
  await mkdir(cache);
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  await writeFile(join(folder, 'project.json'), starter.project);
  await writeFile(join(folder, 'photos.json'), starter.photos);

  let session: ProjectSession;
  const open = async () => { session = new ProjectSession(await loadProject(folder, cache, false)); };
  await open();
  const service = createAuthoringService({
    session: () => session, cache, docs: 'docs',
    check: async () => ({ state: 'ready', revision: (await session.inputs.capture()).revision, diagnostics: [], template: starter.template,
      checks: { bundle: 'passed', declarations: 'passed', layout: 'passed', typescript: 'not-run', fixtures: 'not-run', print: 'passed' } }) as Json,
    changed: () => {}, recovery: (message) => { throw new Error(message); }, import: async () => { throw new Error('No import.'); },
  });

  const names = new Map<string, string>(), counts: Record<string, number> = {};
  const named = (value: string, kind: string) => { if (!names.has(value)) names.set(value, kind + (counts[kind] = (counts[kind] ?? 0) + 1)); return names.get(value)!; };
  const naming = (value: unknown) => JSON.parse(JSON.stringify(value).replace(/\d{4}-\d\d-\d\dT[\d:.]+Z|\b[0-9a-f]{64}\b|\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b/g,
    (found) => found.includes('T') ? 'TIME' : named(found, found.length === 64 ? 'h' : 'u')));
  const real = (value: unknown) => JSON.parse(JSON.stringify(value).replace(/"([hu]\d+)"/g, (whole, name) => { const found = [...names].find(([, one]) => one === name); return found ? '"' + found[0] + '"' : whole; }));

  const steps: Json[] = [];
  const revision = async () => naming((await session.inputs.capture()).revision) as string;
  async function call(name: string, tool: McpToolName, args: Json) {
    let result: Json;
    const signal = new AbortController().signal;
    try {
      result = await service(tool, parseMcpArguments(tool, { project: session.handle, ...real(args) }).args as Json, signal, { name: 'Fixture', session: 'fixture-session' });
    } catch (error) { result = authoringErrorResult(error, signal); }
    steps.push({ name, tool, args, result: naming(result) });
  }
  const apply = (name: string, key: string, expectedRevision: string, operations: Json[], more: Json = {}) =>
    call(name, 'apply_book_changes', { expectedRevision, idempotencyKey: key, label: 'Change ' + key, operations, ...more });
  const list = (name: string, args: Json = {}) => call(name, 'list_book_checkpoints', args);

  // The handle of the book is u1, its first revision h1.
  naming(session!.handle);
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
  await session!.undo('undo');
  steps.push({ name: 'the user takes it back', undo: true });
  await list('Undo is a save of the app', { limit: 1 });

  await session!.close();
  await open();
  steps.push({ name: 'closed and opened again', reopen: true, handle: naming(session!.handle) });
  await apply('a request of the time before', 'spread', steps.find((one) => one.args?.idempotencyKey === 'spread').args.expectedRevision, steps.find((one) => one.args?.idempotencyKey === 'spread').args.operations);
  await apply('its key for something else', 'spread', await revision(), title);
  await session!.close();
  await writeFile(join(folder, 'project.json'), (await readFile(join(folder, 'project.json'), 'utf8')).replace('By an agent', 'By hand'));
  await open();
  steps.push({ name: 'changed while it was closed', reopen: true, handle: naming(session!.handle), replace: ['By an agent', 'By hand'] });
  await list('a change from outside', { limit: 1 });
  await apply('an edit after it', 'after', await revision(), [{ op: 'set_title', title: 'After that' }]);
  await list('which it says', { limit: 1 });
  await session!.close();

  const requests = [
    { expectedRevision: 'a'.repeat(64), label: 'Plain', operations: title },
    { operations: [{ value: { z: 1, '10': 1.5, '9': [true, null], 'é': '😀 “q” \u2028 \\ "', Z: -0, a: 1e21 }, op: 'set_parameter', key: 'k' }], label: 'Order of keys', expectedRevision: 'b'.repeat(64) },
  ];
  const fingerprints = requests.map((args) => ({ args, fingerprint: requestFingerprint('apply_book_changes', { ...args, project: 'p', idempotencyKey: 'k', dryRun: false }) }));
  const text = JSON.stringify({ project: starter.project, photos: starter.photos, template: starter.template, steps, fingerprints }, null, 1) + '\n';
  for (const [name, content] of Object.entries({ 'calls.json': text, ...await inspectFixtures() })) {
    const file = 'mac/Tests/AgentToolsTests/Fixtures/' + name;
    if (process.argv.includes('--check')) {
      if (await readFile(file, 'utf8').catch(() => '') !== content) throw new Error(file + ' is out of date. Run `node mac/Tests/AgentToolsTests/Generator/generate.mjs` and commit the result.');
    } else await writeFile(file, content);
    console.log(name + ': ' + Buffer.byteLength(content) + ' bytes');
  }
} finally { await rm(work, { recursive: true, force: true }); }
