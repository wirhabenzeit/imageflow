// Runs calls one after another against the Electron app's service (desktop/authoring-service.ts), on a copy of the starter book, and writes down what it answers. Only the
// check of the book is made up: it answers with the template's declarations. What differs in every run gets names, by the order in which it first occurs: revisions,
// fingerprints (h1, …), ids (u1, …), ids of new sources (s1, …) and times. The calls use these names too.
import { cp, mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { authoringErrorResult } from '../../../../desktop/authoring-errors';
import { createAuthoringService } from '../../../../desktop/authoring-service';
import { importIntoProject, loadProject } from '../../../../desktop/project';
import { ProjectSession } from '../../../../desktop/project-session';
import { renameSource } from '../../../../desktop/source-actions';
import { parseMcpArguments } from '../../../../src/mcp-contract';
import type { McpToolName } from '../../../../src/mcp-contract';
import { readBook } from '../../BookCoreTests/Generator/shared';
import type { Json } from '../../BookCoreTests/Generator/shared';

export async function recordCalls(work: string) {
  const folder = join(work, 'book'), cache = join(work, 'cache');
  const starter = await readBook('starter', 'sample/starter');
  await cp('sample/starter', folder, { recursive: true });
  await cp('sample/shared/photos', join(folder, 'photos'), { recursive: true });
  await rm(join(folder, 'template'), { recursive: true });
  await mkdir(join(folder, 'template'));
  await mkdir(cache);
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  await writeFile(join(folder, 'project.json'), starter.project);
  await writeFile(join(folder, 'photos.json'), starter.photos);

  let session!: ProjectSession;
  const open = async () => { session = new ProjectSession(await loadProject(folder, cache, false)); };
  await open();
  // What the two hooks do with the session is what desktop/document-session.ts does.
  const service = createAuthoringService({
    session: () => session, cache, docs: 'docs',
    check: async () => ({ state: 'ready', revision: (await session.inputs.capture()).revision, diagnostics: [], template: starter.template,
      checks: { bundle: 'passed', declarations: 'passed', layout: 'passed', typescript: 'not-run', fixtures: 'not-run', print: 'passed' } }) as Json,
    changed: () => {}, recovery: (message) => { throw new Error(message); },
    import: async (request, paths, base, checkpoint) => {
      const { book: next, imported } = await importIntoProject(base, request, paths, undefined, checkpoint);
      if (imported.length && next !== base) { session.adoptExternal(base); session.record(next, 'Import assets', true, false); }
      return { imported };
    },
    rename: async (key, name, base, checkpoint) => {
      const next = await renameSource(base, key, name, checkpoint);
      if (next !== base) session.record(next, 'Asset location changed', false);
      return next;
    },
  });

  const names = new Map<string, string>(), counts: Record<string, number> = {};
  const named = (value: string, kind: string) => { if (!names.has(value)) names.set(value, kind + (counts[kind] = (counts[kind] ?? 0) + 1)); return names.get(value)!; };
  const naming = (value: unknown) => JSON.parse(JSON.stringify(value).replace(/\d{4}-\d\d-\d\dT[\d:.]+Z|\b[0-9a-f]{64}\b|\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b|\b(?:ph|tx|fl)-[0-9a-f]{8}-[0-9a-f]{3}\b/g,
    (found) => found.includes('T') ? 'TIME' : named(found, found.length === 64 ? 'h' : found.length === 15 ? 's' : 'u')));
  const real = (value: unknown) => JSON.parse(JSON.stringify(value).replace(/"([hus]\d+)"/g, (whole, name) => { const found = [...names].find(([, one]) => one === name); return found ? '"' + found[0] + '"' : whole; }));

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
  const recorder = {
    folder, starter, steps, revision, call,
    apply: (name: string, key: string, expectedRevision: string, operations: Json[], more: Json = {}) =>
      call(name, 'apply_book_changes', { expectedRevision, idempotencyKey: key, label: 'Change ' + key, operations, ...more }),
    list: (name: string, args: Json = {}) => call(name, 'list_book_checkpoints', args),
    async undo(name: string) { await session.undo('undo'); steps.push({ name, undo: true }); },
    async reopen(name: string, replace?: [string, string]) {
      await session.close();
      if (replace) await writeFile(join(folder, 'project.json'), (await readFile(join(folder, 'project.json'), 'utf8')).replace(...replace));
      await open();
      steps.push({ name, reopen: true, handle: naming(session.handle), ...(replace ? { replace } : {}) });
    },
    close: () => session.close(),
    /** Files that an agent puts into the book's folder, as Base64. */
    async files(name: string, files: Record<string, string>) {
      for (const [path, bytes] of Object.entries(files)) {
        await mkdir(dirname(join(folder, path)), { recursive: true });
        await writeFile(join(folder, path), Buffer.from(bytes, 'base64'));
      }
      steps.push({ name, files });
    },
    /** What the book says of its sources, and what is in its folder. */
    async sources(name: string) {
      const { texts, files } = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')), photos = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
      const known = new Set(Object.keys(JSON.parse(starter.photos)));
      const added = Object.fromEntries(Object.entries(photos).filter(([id]) => !known.has(id)));
      const inFolder = naming([...await readdir(join(folder, 'texts')), ...await readdir(join(folder, 'files'))]).sort();
      steps.push({ name, sources: naming({ texts, files, photos: added }), inFolder });
    },
  };
  // The handle of the book is u1, its first revision h1.
  naming(session.handle);
  await revision();
  return recorder;
}
