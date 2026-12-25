// Calls of `resolve_sync_conflicts`, answered by the Electron app's own code over a sync folder. Two Macs, which are two folders here, have the book of the engine's tests
// (mac/Tests/SyncTests/EngineSupport.swift); each then has other files, and the calls are made on the first. Without iCloud, windows or anything that syncs by itself.
import { cp, mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { executeResolveSyncConflicts } from '../../../../desktop/agent-sync';
import { AssetFacts } from '../../../../desktop/asset-facts';
import type { AuthoringError } from '../../../../desktop/authoring-service';
import { acquireProjectLock } from '../../../../desktop/persistence';
import { loadProject } from '../../../../desktop/project';
import { configureProxyStore } from '../../../../desktop/proxy-store';
import { configureRenditionCache } from '../../../../desktop/rendition-cache';
import { configureSourceAccess } from '../../../../desktop/source-access';
import { configureSourceStore, SourceStore } from '../../../../desktop/source-store';
import { previewSyncConflicts, syncBook } from '../../../../desktop/sync-engine';
import type { SyncOptions } from '../../../../desktop/sync-engine';
import { updateSyncState } from '../../../../desktop/sync-pull';
import { folderRemote } from '../../../../desktop/sync-store-folder';
import type { Json } from '../../BookCoreTests/Generator/shared';

type Files = Record<string, string>;
const pretty = (value: Json) => JSON.stringify(value, null, 2) + '\n';

export async function syncCalls(work: string) {
  const golden = JSON.parse(await readFile('mac/Tests/BookCoreTests/Fixtures/edits/everything/book.json', 'utf8')) as Json;
  const project: Json = JSON.parse(golden.savedProject), photos: Json = JSON.parse(golden.savedPhotos);
  project.schemaVersion = 3;
  project.spreads = project.spreads.slice(0, 2);
  const text = 'One.\n\nTwo.\n\nThree.\n', start: Files = { 'project.json': pretty(project), 'photos.json': pretty(photos), 'template/index.tsx': 'export default {};\n', 'template/Style.css': 'p { color: red; }\n' };
  for (const path of ['texts/arrival.md', 'texts/notebook.md', 'texts/return.md', 'files/kvaenan.gpx', 'files/table.csv']) start[path] = text;
  /** The manifests as `change` leaves them. */
  const book = (change: (project: Json, photos: Json) => void): Files => {
    const next = structuredClone({ project, photos });
    change(next.project, next.photos);
    return { ...(pretty(next.project) !== pretty(project) ? { 'project.json': pretty(next.project) } : {}), ...(pretty(next.photos) !== pretty(photos) ? { 'photos.json': pretty(next.photos) } : {}) };
  };
  const cases: Json[] = [];
  let runs = 0;
  const run = async (name: string, mine: Files, theirs: Files, calls: Json[]) => {
    const root = join(work, String(++runs)), remote = folderRemote(join(root, 'Shared')), one = join(root, 'one'), other = join(root, 'other');
    await mkdir(join(root, 'Shared'), { recursive: true });
    const write = async (base: string, files: Files) => { for (const [path, content] of Object.entries(files)) { const file = join(base, 'Coast.imageflow', path); await mkdir(dirname(file), { recursive: true }); await writeFile(file, content); } };
    const on = async <T>(base: string, step: (opened: Awaited<ReturnType<typeof loadProject>>) => Promise<T>) => {
      const folder = join(base, 'Coast.imageflow'), cache = join(base, 'cache');
      await SourceStore.drain();
      await mkdir(cache, { recursive: true });
      configureSourceStore(join(base, 'source-cache'));
      configureSourceAccess(join(base, 'source-access'));
      await configureRenditionCache(cache, join(base, 'renditions'));
      await configureProxyStore(join(base, 'proxies'));
      const release = await acquireProjectLock(folder);
      try { return await step(await loadProject(folder, cache)); } finally { await AssetFacts.release(folder); await SourceStore.drain(); await release(); }
    };
    const sync = async (base: string, options: Partial<SyncOptions> = {}) => {
      const outcome = await on(base, (opened) => syncBook({ remote, book: opened, ...options })), remoteId = await remote.remoteId();
      await updateSyncState(join(base, 'Coast.imageflow'), (state) => ({ ...state, remoteId, enabled: true }));
      return outcome;
    };
    await write(one, start);
    await sync(one);
    await cp(join(one, 'Coast.imageflow'), join(other, 'Coast.imageflow'), { recursive: true });
    await sync(other);
    await write(other, theirs);
    if (Object.keys(theirs).length) await sync(other);
    await write(one, mine);
    const answers: Json[] = [];
    for (const args of calls) {
      const answer = await executeResolveSyncConflicts({ defaultSide: 'remote', dryRun: false, ...args }, {
        project: 'the book', revision: async () => null, syncState: () => undefined,
        preview: () => on(one, (opened) => previewSyncConflicts({ remote, book: opened })), sync: (resolveConflicts) => sync(one, { resolveConflicts }),
      }).catch((error: AuthoringError) => ({ error: { code: error.code, message: error.message, ...error.details } }));
      answers.push({ args, answer: plain(answer as Json) });
    }
    const files: Files = {};
    for (const path of Object.keys(start)) files[path] = await readFile(join(one, 'Coast.imageflow', path), 'utf8').catch(() => '');
    cases.push({ name, mine, theirs, answers, after: { project: JSON.parse(files['project.json']), photos: JSON.parse(files['photos.json']), arrival: files['texts/arrival.md'] } });
  };
  const dry = { dryRun: true };

  const mineBoth = book((one, two) => { one.title = 'Mine'; two.segla.caption = 'Mine'; two.shore.caption = 'Only mine'; });
  const theirsBoth = book((one, two) => { one.title = 'Theirs'; two.segla.caption = 'Theirs'; two.cottage.caption = 'Only theirs'; });
  await run('the ids', mineBoth, theirsBoth, [dry]);
  const [first, second] = (cases.pop()!.answers[0].answer.conflicts as Json[]).map(({ id }) => id as string);
  await run('a side for each, and the other for the rest', mineBoth, theirsBoth, [dry, { dryRun: true, choices: { [first]: 'local' } }, { dryRun: true, choices: { [first]: 'local', nowhere: 'remote' } },
    { choices: { nowhere: 'local' } }, { choices: { [first]: 'local' } }, dry, { choices: { [second]: 'local' } }, {}]);
  await run('this Mac everywhere', mineBoth, theirsBoth, [{ dryRun: true, defaultSide: 'local' }, { defaultSide: 'local' }]);
  const heading = book((one) => { one.spreads[0].params.heading = 'Edited'; }), removed = book((one) => { one.spreads.shift(); });
  for (const side of ['local', 'remote']) await run('a spread that the other Mac removed: ' + side, heading, removed, [dry, { defaultSide: side }]);
  const line = (word: string) => ({ 'texts/arrival.md': word + '.\n\nTwo.\n\nThree.\n' });
  await run('the same line of a text, with a copy', line('Mine'), line('Theirs'), [dry, {}]);
  await run('the same without a copy', line('Mine'), line('Theirs'), [dry, { keepBackup: false, defaultSide: 'local' }]);
  await run('a copy that nobody suggested', book((one) => { one.title = 'Mine'; }), book((one) => { one.title = 'Theirs'; }), [dry, { keepBackup: true }]);
  await run('different parts', book((one) => { one.title = 'Mine'; }), book((_, two) => { two.segla.caption = 'Theirs'; }), [dry, {}]);
  await run('only the other Mac', {}, book((one) => { one.title = 'Theirs'; }), [dry, {}, dry]);
  await run('only this Mac', book((one) => { one.title = 'Mine'; }), {}, [dry, {}, dry]);
  await run('versions that cannot be merged', book((one) => { one.template = { id: 'other', version: '1' }; }), book((one) => { one.title = 'Theirs'; }), [dry, { choices: { [first]: 'local' } }, { defaultSide: 'local' }]);
  configureProxyStore(undefined);
  return JSON.stringify({ cases }, null, 1) + '\n';
}

/** Without what is another one each time. */
function plain({ pushed, pulled, conflictCopy, remoteDate, revision: _, ...answer }: Json): Json {
  const notice = answer.notice && conflictCopy ? answer.notice.replace(conflictCopy, 'COPY') : answer.notice;
  return { ...answer, ...(notice ? { notice } : {}), ...(pushed ? { pushed: pushed.length } : {}), ...(pulled ? { pulled: true } : {}), ...(conflictCopy ? { conflictCopy: true } : {}), ...(remoteDate ? { remoteDate: true } : {}) };
}
