// Asks the Electron app's service (desktop/authoring-service.ts) for everything `inspect_book` and `get_authoring_context` say of a book without a rendered page. Only the check of
// the book is made up: it answers with the template's declarations, and like the native app says that nothing was drawn.
//
// The handle, the revision and the folder of the book are written as HANDLE, REVISION and ROOT, and the declarations of the whole template as TEMPLATE. Of what ImageFlow ships (topics,
// examples, capabilities) only the names are kept, or each change of a sentence in docs/ would change these files; the Swift tests compare the texts with docs/ itself.
import { cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { authoringErrorResult } from '../../../../desktop/authoring-errors';
import { createAuthoringService } from '../../../../desktop/authoring-service';
import { configurePersistence } from '../../../../desktop/persistence';
import { loadProject } from '../../../../desktop/project';
import { ProjectSession } from '../../../../desktop/project-session';
import { templateHash } from '../../../../desktop/template-library';
import { photoSheetLayout } from '../../../../src/authoring-artwork';
import { fitted } from '../../../../desktop/photo-sheet';
import { pageSequence } from '../../../../src/format';
import { layoutFootprint } from '../../../../src/layouts';
import { parseMcpArguments } from '../../../../src/mcp-contract';
import type { McpToolName } from '../../../../src/mcp-contract';
import { everything } from '../../BookCoreTests/Generator/books';
import { clone, inFormat, pretty, readBook, readTemplate } from '../../BookCoreTests/Generator/shared';
import type { Book, Json } from '../../BookCoreTests/Generator/shared';

type Asked = [name: string, tool: McpToolName, args: Json];
const inspect = (name: string, view: string, args: Json = {}): Asked => [name, 'inspect_book', { view, ...args }];
const context = (name: string, args: Json = {}): Asked => [name, 'get_authoring_context', args];

/** What is asked of every book. */
function questions({ project, photos }: Book): Asked[] {
  const { spreads, texts } = JSON.parse(project), ids = Object.keys(JSON.parse(photos)), text = Object.values<Json>(texts ?? {}).find((path) => typeof path === 'string');
  return [
    inspect('at a glance', 'summary'),
    inspect('all spreads', 'spreads', { limit: 100 }),
    inspect('some of them', 'spreads', { offset: 1, limit: 2 }),
    inspect('beyond the last', 'spreads', { offset: 1000 }),
    inspect('one spread', 'spreads', { spread: spreads[1].id }),
    inspect('no such spread', 'spreads', { spread: 'nowhere-to-be-found' }),
    inspect('the cover', 'cover'),
    inspect('parameters and declarations', 'parameters', { limit: 100 }),
    inspect('parameters of one spread', 'parameters', { spread: spreads[0].id }),
    inspect('all sources', 'sources', { limit: 100 }),
    inspect('the texts', 'sources', { kind: 'text' }),
    inspect('the files', 'sources', { kind: 'file', limit: 1 }),
    inspect('photos by name', 'sources', { photos: [ids[1], ids[0], ids[1]] }),
    inspect('a photo by a wrong name', 'sources', { photos: [ids[0], ids[1] + 'x'] }),
    inspect('a photo like no other', 'sources', { photos: ['zzzzzzzzzzzzzzzzzzzzzzzzzz'] }),
    inspect('photos nobody shows', 'sources', { unplaced: true }),
    inspect('photos of a time', 'sources', { captured: { from: '2020', to: '2026-06' }, limit: 100 }),
    inspect('photos on a sheet', 'sources', { photos: ids.slice(0, 5), sheet: { columns: 3, maxEdge: 700 } }),
    inspect('a sheet of the second page', 'sources', { offset: 2, limit: 4, sheet: { format: 'png' } }),
    inspect('a sheet of nothing', 'sources', { captured: { to: '1900' }, sheet: {} }),
    context('the first call'),
    context('topics alone', { docs: ['geometry', 'authoring-workflow', 'geometry'] }),
    context('an example alone', { includeExamples: ['minimal'] }),
    context('no such example', { includeExamples: ['minimal', 'maximal'] }),
    context('files', { includeSource: ['template/index.tsx', ...(text ? [text] : [])], docs: ['geometry'] }),
    context('files and the rest', { includeSource: ['template/index.tsx'], includeTemplate: true, includeExamples: true }),
  ];
}

const checks = { bundle: 'passed', declarations: 'passed', layout: 'not-run', typescript: 'not-run', fixtures: 'not-run', print: 'not-run' };
const brokenCode = 'export default defineTemplate({\n  id: "broken",\n  label: }\n';
/** What a check says of a template that does not compile. */
const fault = { state: 'error', checks: { ...checks, bundle: 'failed', declarations: 'not-run' },
  diagnostics: [{ code: 'template-compile-error', stage: 'template', severity: 'error', message: 'Expected ")" but found "}"', location: { path: 'template/index.tsx', line: 3, column: 7 } }] };

async function cases(book: Book, sample: string): Promise<string> {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-agent-inspect-')));
  try {
    const folder = join(work, 'book'), cache = join(work, 'cache');
    configurePersistence(join(work, 'state'));
    await cp(join('sample', sample), folder, { recursive: true });
    await cp('sample/shared/photos', join(folder, 'photos'), { recursive: true });
    await mkdir(cache);
    await writeFile(join(folder, 'project.json'), book.project);
    await writeFile(join(folder, 'photos.json'), book.photos);
    const session = new ProjectSession(await loadProject(folder, cache, false)), project = session.book.project;
    const template = inFormat(book.template, project.format), pages = pageSequence(project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format).count;
    let isBroken = false;
    const service = createAuthoringService({ session: () => session, cache, docs: 'docs', changed: () => {}, recovery: (message) => { throw new Error(message); }, import: async () => { throw new Error('No import.'); },
      check: async () => ({ revision: (await session.inputs.capture()).revision, ...(isBroken ? fault : { state: 'ready', diagnostics: [], render: { template, pages }, checks }) }) as Json });

    const steps: Json[] = [];
    async function call([name, tool, args]: Asked, more: Json = {}) {
      let result: Json;
      const signal = new AbortController().signal, revision = (await session.inputs.capture()).revision;
      try {
        result = await service(tool, parseMcpArguments(tool, { project: session.handle, ...args }).args as Json, signal, { name: 'Fixture', session: 'fixture-session' });
      } catch (error) { result = authoringErrorResult(error, signal); }
      result = JSON.parse(JSON.stringify(result).replaceAll(session.handle, 'HANDLE').replaceAll(revision, 'REVISION').replaceAll(JSON.stringify(folder), '"ROOT"'));
      if (JSON.stringify(result.template) === JSON.stringify(template)) result.template = 'TEMPLATE';
      if (result.image) result.image.data = 'IMAGE';
      if (result.guide) result.guide = 'GUIDE';
      if (result.topics) result.topics = result.topics.map(({ id }: Json) => id);
      if (result.docs) result.docs = Object.keys(result.docs);
      if (result.examples) result.examples = result.examples.map(({ name, source }: Json) => name + (source ? ' in full' : ''));
      if (result.capabilities) result.capabilities = 'CAPABILITIES';
      for (const source of Object.values<Json>(result.sources ?? {})) source.text = source.text.length;
      steps.push({ name, tool, args, result, ...more });
    }
    for (const asked of questions(book)) await call(asked);
    if (book.name === 'everything') {
      for (const spread of ['twins-', 'twins-o', 'twins', 'pages', 'aside', 'half']) await call(inspect('a spread that begins with ' + spread, 'parameters', { spread }));
    }
    // Once to see it, once more to see that it is only counted.
    const index = join(folder, 'template/index.tsx'), code = await readFile(index, 'utf8');
    const breaks = async (broken: boolean) => { isBroken = broken; await writeFile(index, broken ? brokenCode : code); };
    await breaks(true);
    for (const view of ['summary', 'spreads', 'cover', 'parameters', 'sources']) await call(inspect('a broken template: ' + view, view, { limit: 3 }), { broken: true });
    await call(context('a broken template'), { broken: true });
    await breaks(false);
    await call(inspect('mended', 'summary'));

    // They are loaded in no particular order.
    const facts = Object.fromEntries([...session.book.photos].sort(([a], [b]) => a < b ? -1 : 1).map(([id, photo]) => {
      const { width, height, captured, location, camera, extra } = photo as Json;
      return [id, { width, height, captured, location, camera, extra }];
    }));
    await session.close();
    return '{\n' + Object.entries({ project: book.project, photos: book.photos, template: book.template, facts, fault: fault.diagnostics, broken: brokenCode }).map(([key, value]) => JSON.stringify(key) + ': ' + JSON.stringify(value)).join(',\n')
      + ',\n"steps": [\n' + steps.map((step) => JSON.stringify(step)).join(',\n') + '\n]\n}\n';
  } finally { await rm(work, { recursive: true, force: true }); }
}

function sheets() {
  const sizes = [[[3, 2]], [[6000, 4000], [4000, 6000], undefined], Array.from({ length: 48 }, (_, n) => n % 3 ? [4000, 3000] : [3000, 4000]), [[10000, 100], [100, 10000]]] as ([number, number] | undefined)[][];
  const layouts = sizes.flatMap((photos) => [[1600, 6], [400, 1], [997, 8]].map(([maxEdge, columns]) => {
    const { cells, ...sheet } = photoSheetLayout(photos.map((size) => size && { width: size[0], height: size[1] }), maxEdge, columns);
    return { sizes: photos.map((size) => size ?? null), maxEdge, columns, sheet, cells: cells.map(({ x, y, width, height, label }) => [x, y, width, height, label.x, label.y, label.width]) };
  }));
  const texts = [['short', 200], ['a-rather-long-photo-identifier-0123456789', 120], ['2026-07-12 13:30:00', 60], ['abcdef', 10]].map(([text, width]) => ({ text, width, fitted: fitted(text as string, width as number, 11) }));
  return JSON.stringify({ layouts, texts }) + '\n';
}

/** The files by name. */
export async function inspectFixtures(): Promise<Record<string, string>> {
  const files: Record<string, string> = { 'photo-sheets.json': sheets() };
  for (const name of ['starter', 'calendar', 'typography']) {
    // The declarations are those of the template's own format, which the native app reads.
    const book = await readBook(name, join('sample', name)), project = JSON.parse(book.project);
    // One that says which files it was made from, as a book made in the app does.
    if (name === 'typography') project.template.hash = await templateHash(join('sample', name, 'template'));
    files['inspect-' + name + '.json'] = await cases({ ...book, project: pretty(project), template: await readTemplate(join('sample', name, 'template'), undefined) }, name);
  }
  const all = everything(await readBook('starter', 'sample/starter')), project = JSON.parse(all.project);
  for (const id of ['twins-one', 'twins-two']) project.spreads.splice(2, 0, { ...clone(project.spreads[1]), id });
  // Made from other files than it has now.
  project.template.hash = '0'.repeat(64);
  files['inspect-everything.json'] = await cases({ ...all, project: pretty(project) }, 'starter');
  return files;
}
