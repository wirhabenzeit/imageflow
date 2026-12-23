import { authoringSnapshotState } from './authoring-sdk';
import { layoutFootprint } from '../src/layouts';
import type { FileSourceEntry } from '../src/source-locations';
import { sourceEntries, sourcePath, sourceLinked } from '../src/source-locations';
import { DependencyInstallError } from './dependency-install';
import { createHash, randomUUID } from 'node:crypto';
import { lstat, readFile, readdir, realpath, stat } from 'node:fs/promises';
import { basename, extname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { capabilities as templateCapabilities, contract1Capabilities, runtimeExports } from '../src/runtime-exports';
import type { AuthoringCheckRequest, AuthoringCheckResult } from '../src/authoring-check';
import { checksCover } from '../src/authoring-check';
import { coverLayoutsFor, resolveCover } from '../src/cover';
import type { AuthoringDiagnostic } from '../src/authoring';
import type { ActiveBookEditor, ImportRequest } from '../src/desktop';
import { applyProjectCommands, ProjectCommandError } from '../src/project-commands';
import { withDefaultCover } from '../src/default-cover';
import { pageLabel, pageSequence } from '../src/format';
import { inspectedKept, inspectedSets } from '../src/page-editor';
import { sourceUsage } from '../src/editing';
import { ProjectRevisionError, sameBook } from './revisions';
import type { ProjectInputCapture, ProjectInputIndex } from './revisions';
import { loadProject, readProjectDocument, withProjectFiles } from './project';
import type { CheckDraft } from './check';
import type { PreviewRequest } from '../src/preview';
import { spreadByPrefix } from '../src/preview';
import type { InspectionRequest } from '../src/inspection';
import { inspectionPrints } from '../src/photo-resolution';
import { photoExtensions } from './photos';
import { importablePhotoExtensions } from './photo-decode';
import { heicAdvice, isHeic } from '../src/import-feedback';
import { captureFields } from '../src/photo-metadata';
import type { CaptureMetadata } from '../src/photo-metadata';

const captureOf = (photo: CaptureMetadata | undefined) =>
  Object.fromEntries(captureFields.flatMap((field) => photo?.[field] ? [[field, photo[field]]] : [])) as CaptureMetadata;
import type { OpenProject } from './project';
import type { ProjectSession } from './project-session';
import { changedBetween, CommittedProjectSaveError, readSaveLedger } from './persistence';
import type { CheckpointRecord, SaveCheckpoint } from './persistence';
import type { McpClientSession } from './mcp-connection';
import { coverFixturePlan, FixtureError, fixtureCases, fixtureFits, fixtureLimits, fixtureRequestSchema, planFixtures } from '../src/fixtures';
import type { FixtureCell } from '../src/fixtures';
import type { FixtureCellReport, FixtureReport } from '../src/authoring-check';
import { cellReport, fixtureAssets, fixtureDraft, fixtureFindings, fixtureNotEvaluated, mergeFormatFindings } from './fixtures';
import { photoSheet } from './photo-sheet';
import { capturedWithin } from '../src/photo-sheet';
import type { PhotoChoice } from '../src/photo-sheet';
import { closestIds } from '../src/closest-ids';
import { templateFiles, templateHash } from './template-library';
import { docTopics } from '../src/doc-topics';
import { slowLayoutCode } from '../src/layout-time';
import { mcpFormerToolNames } from '../src/mcp-contract';
import type { McpToolArguments } from '../src/mcp-contract';

// Fixture checks share the bridge's three-minute call deadline with queueing, so they stop starting renders after this.
const fixtureBudgetMs = 60_000;

// Retries of calls whose inputs changed while they ran (API-007): each waits a little longer, and for the book to be
// quiet, before the next attempt.
const changedAttempts = 4;
const changedBackoffMs = 150;
const changedQuietMs = 400;
const changedSettleMs = 3000;
// No new attempt starts after this, so a slow call, such as a fixture check, stays within the bridge's call deadline.
const changedBudgetMs = 30_000;
const pause = (ms: number, signal: AbortSignal) => new Promise<void>((resolve, reject) => {
  const timer = setTimeout(() => { signal.removeEventListener('abort', abort); resolve(); }, ms);
  const abort = () => { clearTimeout(timer); reject(signal.reason); };
  signal.addEventListener('abort', abort, { once: true });
});

const omitDefinition = <T extends { definition: string }>({ definition: _definition, ...rest }: T) => rest;

// The render summary of a check_book reply (API-005). The book-wide lists, a few kilobytes for a long book, are
// counted, and listed for the spreads the request addressed: the previewed, inspected and drafted ones. `include`
// lists them in full. render.errors and render.warnings repeat the reply's diagnostics, so they are left out.
type RenderList = 'units' | 'flow' | 'anchors';
export function compactRender(render: NonNullable<AuthoringCheckResult['render']>, report: { image?: unknown; draft?: { affectedSpreads?: string[] } | { applied: boolean } }, args: { include?: string[] }) {
  const { template: _template, errors: _errors, warnings: _warnings, units, flow, anchors, ...rest } = render;
  const image = report.image as { spread?: string; cells?: { spread: string }[] } | undefined;
  // A document setting affects every spread: that addresses none of them (API-005).
  const affected = report.draft && 'affectedSpreads' in report.draft ? report.draft.affectedSpreads : undefined;
  const everywhere = !!affected && affected.length > 1 && units.every(({ spread }) => !spread || affected.includes(spread));
  const addressed = new Set([image?.spread, ...image?.cells?.map(({ spread }) => spread) ?? [],
    // The spread that was inspected, however the request named it: by the start of its ID, or as a draft's $ref.
    render.inspection?.spread,
    // A removed spread has no units left to list.
    ...(affected && !everywhere ? affected.filter((id) => units.some(({ spread }) => spread === id)) : [])].filter((id): id is string => !!id && !id.startsWith('$')));
  const include = new Set<string>(args.include ?? []);
  const listed = (list: RenderList) => include.has(list) || addressed.size > 0;
  const flowSpread = (key: string) => key.split(':', 1)[0];
  return {
    ...rest,
    counts: { units: units.length, flow: Object.keys(flow).length, anchors: anchors.length },
    ...(listed('units') ? { units: include.has('units') ? units : units.filter(({ spread }) => addressed.has(spread)) } : {}),
    ...(listed('flow') ? { flow: include.has('flow') ? flow : Object.fromEntries(Object.entries(flow).filter(([key]) => addressed.has(flowSpread(key)))) } : {}),
    ...(listed('anchors') ? { anchors: include.has('anchors') ? anchors : anchors.filter(({ spread }) => addressed.has(spread)) } : {}),
  };
}

/**
 * Findings as a reply: one that is the same problem in many places names the first few of them, and `details.places` how
 * many there are (API-014). With Lightroom closed every placed photo is one. `include: ["occurrences"]` lists them all.
 */
export function compactDiagnostics(diagnostics: AuthoringDiagnostic[], all = false): AuthoringDiagnostic[] {
  return all ? diagnostics : diagnostics.map((diagnostic) => !diagnostic.occurrences || diagnostic.occurrences.length <= shownOccurrences ? diagnostic
    : { ...diagnostic, occurrences: diagnostic.occurrences.slice(0, shownOccurrences), details: { ...diagnostic.details, places: diagnostic.occurrences.length } });
}
const shownOccurrences = 3;

// Connections remembered by `diagnosticsSince`, the most recent ones: a session lasts as long as its client is attached.
const sessionsKept = 64;
// A slow layout's measured time differs in every check: it is the same finding all the same.
const lasting = (diagnostic: AuthoringDiagnostic) => diagnostic.code === slowLayoutCode
  ? { code: diagnostic.code, location: diagnostic.location, layout: diagnostic.details?.layout } : diagnostic;
const findingKey = (diagnostic: AuthoringDiagnostic) => createHash('sha256').update(JSON.stringify(lasting(diagnostic))).digest('hex');
/**
 * The diagnostics of a reply, as what changed since this connection was last given the book's findings: those new or
 * different since then are listed, those it has seen already are counted, as are those that went. Previews, close-ups
 * and checks after each edit repeated every finding, about 4 KB each time (API-005, 27 Nov). `seen` remembers by
 * session: the connection hands every call an object of its own, so remembering by object never matched in the app
 * (beta.27). `full` lists every finding (the first call of a connection always does); `remember` is false for a reply
 * that does not describe the saved book (a draft, fixtures), which leaves the memory as it was.
 */
export function diagnosticsSince(seen: Map<string, ReadonlySet<string>>, session: string, diagnostics: AuthoringDiagnostic[],
  { full = false, remember = true }: { full?: boolean; remember?: boolean } = {}) {
  const keys = diagnostics.map(findingKey);
  const before = seen.get(session);
  if (remember) rememberFindings(seen, session, diagnostics);
  if (full || !before) return { diagnostics };
  const fresh = diagnostics.filter((_, index) => !before.has(keys[index]));
  const known = diagnostics.filter((_, index) => before.has(keys[index]));
  const now = new Set(keys);
  const resolved = [...before].filter((key) => !now.has(key)).length;
  if (!known.length) return { diagnostics };
  const count = (severity: string) => known.filter((diagnostic) => diagnostic.severity === severity).length;
  return { diagnostics: fresh, diagnosticsUnchanged: { errors: count('error'), warnings: count('warning'), ...(resolved ? { resolved } : {}),
    notice: 'Findings this connection was given before and that are still there are counted, not listed; check_book with include: ["occurrences"] lists every finding.' } };
}

/**
 * Records `diagnostics` as what this connection was last given (`diagnosticsSince`). A reply that may still fail after
 * it was built (a source changed meanwhile) records them only once it is sure to be sent: findings it never delivered
 * would otherwise be counted as seen on the retry.
 */
export function rememberFindings(seen: Map<string, ReadonlySet<string>>, session: string, diagnostics: readonly AuthoringDiagnostic[]) {
  seen.delete(session);
  seen.set(session, new Set(diagnostics.map(findingKey)));
  for (const oldest of seen.keys()) { if (seen.size <= sessionsKept) break; seen.delete(oldest); }
}

type PhotoRecord = { id: string; captured?: CaptureMetadata['captured']; usage?: unknown[]; [field: string]: unknown };
/** The photos an inspection asks for (API-015): those named, in that order, or else by capture time, undated ones last. */
export function chosenPhotos(photos: PhotoRecord[], { photos: named, unplaced, captured }: PhotoChoice) {
  const byId = new Map(photos.map((photo) => [photo.id, photo]));
  const chosen = named ? [...new Set(named)].map((id) => {
    const photo = byId.get(id);
    if (photo) return photo;
    const likely = closestIds(id, [...byId.keys()], 3);
    throw new AuthoringError('SOURCE_NOT_FOUND', 'The book has no photo ' + id + '.' + (likely.length ? ' Did you mean ' + likely.join(', ') + '?' : ' List them with inspect_book view sources.'));
  }) : photos.toSorted((a, b) => {
    // Code-point order: a time is ASCII, and '~' comes after every digit.
    const [x, y] = [a.captured?.dateTime ?? '~', b.captured?.dateTime ?? '~'];
    return x < y ? -1 : x > y ? 1 : a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  });
  return chosen.filter((photo) => (!unplaced || !photo.usage?.length) && (!captured || capturedWithin(photo.captured?.dateTime, captured)));
}

/** A fixture report as a reply: one that passed is named by its layout, case and format alone (API-005). */
export function compactFixtures(report: FixtureReport) {
  return { ...report, cells: report.cells.map((cell) => {
    if (cell.state !== 'passed') return cell;
    const { layout, case: fixture, format, state } = cell;
    return { layout, case: fixture, format, state };
  }) };
}

export class AuthoringError extends Error {
  constructor(readonly code: string, message: string, readonly details?: Record<string, unknown>) { super(message); }
}
// What a check reports when it could not be made as asked, as distinct from what it found in the book or its template:
// these are the call's own failure, so the tool returns them as its error, with the code every other tool gives the
// same condition. Everything else a check finds stays in its diagnostics, and the call succeeds.
const checkFailures: Record<string, string> = {
  'revision-conflict': 'REVISION_CONFLICT', 'source-changed': 'SOURCE_CHANGED', 'invalid-check-request': 'INVALID_TOOL_ARGUMENTS',
  'invalid-preview-request': 'INVALID_PREVIEW_REQUEST', 'spread-not-found': 'SPREAD_NOT_FOUND', 'preview-target-not-found': 'PREVIEW_TARGET_NOT_FOUND',
  'preview-capture-failed': 'PREVIEW_CAPTURE_FAILED', 'cover-unavailable': 'COVER_UNAVAILABLE',
};
type Hooks = {
  session: () => ProjectSession | undefined;
  activeEditor?: () => ActiveBookEditor | undefined;
  // The book's sync between Macs (desktop/agent-sync.ts), only for a book that syncs on this Mac (API-025).
  syncState?: () => object | undefined;
  cache: string;
  // The app's docs folder: template API topics in template-api/ (listed in topics.json) and example templates in examples/.
  docs: string;
  check: (book: OpenProject, request: AuthoringCheckRequest, signal: AbortSignal, index?: ProjectInputIndex, draft?: CheckDraft) => Promise<AuthoringCheckResult>;
  changed: (book: OpenProject) => void;
  recovery: (message: string) => void;
  import: (request: ImportRequest, paths: string[], base: OpenProject, checkpoint?: SaveCheckpoint) => Promise<{ imported: string[] }>;
  // Renames a stored text or file (desktop/source-actions.ts renameSource) and returns the book with its new path.
  rename?: (key: string, name: string, base: OpenProject, checkpoint: SaveCheckpoint) => Promise<OpenProject>;
  // Installs the template's packages outside the book and rebuilds template/vendor/ (ADR 0006).
  dependencies?: (signal: AbortSignal) => Promise<Record<string, unknown>>;
  // Inspects or resolves sync conflicts on a diverged book with 3-way merge.
  resolveSyncConflicts?: (args: McpToolArguments['resolve_sync_conflicts'], signal: AbortSignal) => Promise<Record<string, unknown>>;
  // The installed app's authoring SDK, to tell whether the template's .imageflow-sdk snapshot is current.
  authoringTypes?: () => string | undefined;
};

const canonical = (value: unknown): unknown => Array.isArray(value) ? value.map(canonical)
  : value && typeof value === 'object' ? Object.fromEntries(Object.keys(value).sort()
    .filter((key) => (value as Record<string, unknown>)[key] !== undefined)
    .map((key) => [key, canonical((value as Record<string, unknown>)[key])])) : value;

/**
 * Identifies a write request across sessions (docs/mcp.md): the SHA-256 of the JSON text of { arguments, tool }, with
 * object keys sorted at every level and no whitespace. Arguments are the validated tool arguments, so a label is
 * trimmed, without project, idempotencyKey and dryRun.
 */
export function requestFingerprint(tool: string, args: Record<string, unknown>) {
  const { project: _project, idempotencyKey: _key, dryRun: _dryRun, ...rest } = args;
  return createHash('sha256').update(JSON.stringify(canonical({ tool, arguments: rest }))).digest('hex');
}

const manifestNames = ['project.json', 'photos.json'] as const;
const startOf = (record: CheckpointRecord) =>
  Object.fromEntries(manifestNames.map((name) => [name, record.manifests[name].before])) as Record<typeof manifestNames[number], string>;
// An agent's entry counts what it changed; the lists themselves, up to 200 changes and spreads each, come when asked for
// (API-014 of 25 November, evening), and with the entry of one idempotencyKey, which is asked for after a lost reply.
function checkpointView(record: CheckpointRecord, outside: string[], full: boolean) {
  const { changes, affectedSpreads, references, sources, ...mcp } = record.mcp ?? {};
  return {
    checkpointId: record.checkpoint, time: record.time, origin: record.origin, label: record.label,
    changed: [...manifestNames.filter((name) => record.manifests[name].before !== record.manifests[name].after), ...(record.pull?.files ?? [])],
    ...(outside.length ? { changedOutsideBefore: outside } : {}),
    ...(record.pull ? { pull: record.pull } : {}),
    ...(record.mcp ? { mcp: full ? record.mcp : { ...mcp, ...(changes ? { changeCount: changes.length } : {}),
      ...(affectedSpreads ? { affectedSpreadCount: affectedSpreads.length } : {}), ...(sources ? { sourceCount: sources.length } : {}) } } : {}),
  };
}

async function contained(root: string, path: string, allowed: string[]) {
  if (isAbsolute(path) || !allowed.some((prefix) => path.startsWith(prefix + '/'))) {
    throw new AuthoringError('PATH_NOT_ALLOWED', 'Use a relative path inside ' + allowed.join('/ or ') + '/.');
  }
  const actual = await realpath(resolve(root, path));
  const within = relative(root, actual);
  if (within.startsWith('..' + sep) || isAbsolute(within) ||
      !allowed.some((prefix) => within.startsWith(prefix + sep))) {
    throw new AuthoringError('PATH_NOT_ALLOWED', 'The path points outside the book folder it must be in.');
  }
  return actual;
}

async function contextInputs(index: ProjectInputIndex, signal: AbortSignal): Promise<{ inputs?: ProjectInputCapture; failure?: string }> {
  try { return { inputs: await index.capture({ signal }) }; }
  catch (error) {
    signal.throwIfAborted();
    if (!(error instanceof ProjectRevisionError)) throw error;
    if (error.code === 'source-changed') throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while preparing context. Check again.');
    return { failure: JSON.stringify([error.code, error.path]) };
  }
}

async function contextSource(folder: string, path: string, signal: AbortSignal) {
  signal.throwIfAborted();
  const actual = await contained(folder, path, ['template', 'texts']);
  if (!['.ts', '.tsx', '.css', '.json', '.md'].includes(extname(actual))) throw new AuthoringError('SOURCE_TYPE_NOT_SUPPORTED', 'Context reads support TS, TSX, CSS, JSON and Markdown files.');
  const observe = async () => {
    const info = await stat(actual, { bigint: true });
    return { stamp: [info.dev, info.ino, info.size, info.mtimeNs, info.ctimeNs].join(':'), size: info.size, regular: info.isFile() };
  };
  const before = await observe();
  if (!before.regular) throw new AuthoringError('SOURCE_TYPE_NOT_SUPPORTED', 'Context reads require regular source files.');
  if (before.size > 512_000n) throw new AuthoringError('SOURCE_TOO_LARGE', 'Read this source using your workspace tools; it exceeds 512 KB.');
  const bytes = await readFile(actual, { signal });
  if (before.stamp !== (await observe()).stamp || actual !== await contained(folder, path, ['template', 'texts'])) {
    throw new AuthoringError('SOURCE_CHANGED', 'Source ' + path + ' changed while preparing context.');
  }
  return { text: bytes.toString('utf8').slice(0, 32_000), sha256: createHash('sha256').update(bytes).digest('hex'),
    truncated: bytes.length > 32_000, observation: before.stamp };
}

// Folders nobody edits file by file are listed once: the generated ones (the saved dependency bundle and the authoring
// SDK) and the bundled fonts, which the template's own source names.
const generatedTemplateFolders = ['template/vendor/', 'template/.imageflow-sdk/', 'template/fonts/'];

async function contextTemplateFiles(folder: string) {
  const root = join(folder, 'template');
  if (await realpath(root) !== root) throw new AuthoringError('PATH_NOT_ALLOWED', 'The template folder points outside its expected location.');
  const entries = await readdir(root, { recursive: true, withFileTypes: true });
  const files = entries.filter((entry) => entry.isFile()).map((entry) => relative(folder, join(entry.parentPath, entry.name)).split(sep).join('/'));
  const listed = new Set(files.map((path) => generatedTemplateFolders.find((prefix) => path.startsWith(prefix)) ?? path));
  return [...listed].sort().slice(0, 200);
}

async function templateObservation(folder: string, signal: AbortSignal) {
  signal.throwIfAborted();
  const root = join(folder, 'template');
  const files = await templateFiles(root);
  const stamps = [];
  for (const file of files) {
    signal.throwIfAborted();
    const info = await lstat(join(root, file), { bigint: true });
    if (!info.isFile()) throw new AuthoringError('SOURCE_CHANGED', 'Template files changed while inspecting.');
    stamps.push([file, info.dev, info.ino, info.size, info.mtimeNs, info.ctimeNs].join(':'));
  }
  return { files, key: JSON.stringify(stamps) };
}

function failureIdentity(error: unknown) {
  if (!(error instanceof Error)) return JSON.stringify([typeof error, String(error)]);
  return JSON.stringify([error.name, 'code' in error ? error.code : undefined, error.message]);
}

const settledState = (results: PromiseSettledResult<unknown>[]) => JSON.stringify(results.map((result) => result.status === 'fulfilled'
  ? ['fulfilled', result.value] : ['rejected', failureIdentity(result.reason)]));

function sameDocuments(before: PromiseSettledResult<{ source: Buffer }>[], after: PromiseSettledResult<{ source: Buffer }>[]) {
  return before.every((document, index) => {
    const current = after[index];
    if (document.status === 'fulfilled' && current.status === 'fulfilled') return document.value.source.equals(current.value.source);
    return document.status === 'rejected' && current.status === 'rejected' && failureIdentity(document.reason) === failureIdentity(current.reason);
  });
}

// Complete example templates shipped next to the API reference. The first line of each is its description.
// Every example is listed; only the requested ones carry their source.
async function templateExamples(docs: string, include: boolean | string[] | undefined) {
  const folder = join(docs, 'examples');
  const names = (await readdir(folder)).filter((name) => name.endsWith('.tsx')).sort();
  const examples = await Promise.all(names.map(async (name) => {
    const source = await readFile(join(folder, name), 'utf8');
    return { name: basename(name, '.tsx'), description: source.split('\n', 1)[0].replace(/^\/\/\s*/, ''), source };
  }));
  const wanted = Array.isArray(include) ? new Set(include) : undefined;
  const missing = [...wanted ?? []].filter((name) => !examples.some((example) => example.name === name));
  if (missing.length) {
    throw new AuthoringError('EXAMPLE_NOT_FOUND', 'No example named ' + missing.join(', ') + '. Examples: ' + examples.map(({ name }) => name).join(', ') + '.');
  }
  return examples.map(({ source, ...example }) => include === true || wanted?.has(example.name) ? { ...example, source } : example);
}

// The template API reference, one Markdown file per topic. The context lists the topics; agents request the ones they need.
async function referenceTopics(docs: string, requested: string[]) {
  const folder = join(docs, 'template-api');
  const topics = await Promise.all(docTopics.map(async (topic) => ({ ...topic, bytes: (await stat(join(folder, topic.id + '.md'))).size })));
  const missing = requested.filter((id) => !topics.some((topic) => topic.id === id));
  if (missing.length) {
    throw new AuthoringError('DOC_NOT_FOUND', 'No reference topic ' + missing.join(', ') + '. Topics: ' + topics.map(({ id }) => id).join(', ') + '.');
  }
  const texts = await Promise.all(requested.map((id) => readFile(join(folder, id + '.md'), 'utf8')));
  return { topics, docs: Object.fromEntries(requested.map((id, index) => [id, texts[index]])) };
}

/**
 * Whether a call asks only for what ImageFlow ships, reference topics and example templates: it needs nothing of the
 * book, so it is answered at once, also while the book is busy or other calls wait (API-009).
 */
export const isReferenceCall = (name: string, args: Record<string, any>) => name === 'get_authoring_context' &&
  !args.includeTemplate && !args.includeSource?.length && !!(args.docs?.length || args.includeExamples);

/**
 * What commands need to know of a photo beyond its registry entry: its size, and the caption its source gives it. One
 * saved in the book is left out: the batch may have changed it.
 */
export const loadedPhoto = (book: OpenProject) => (id: string) => {
  const photo = book.photos.get(id) ?? book.unavailablePhotos?.[id];
  return photo && { width: photo.width, height: photo.height, caption: photo.provided?.caption };
};

/**
 * Whether a photo's capture time is at this Mac's UTC offset rather than its own (API-020): an Apple Photos photo whose
 * original's offset, and place, ImageFlow has not read yet. The time is then right as an instant but its wall clock may
 * be hours off.
 */
/** Changed input paths for a message: the first few, then how many more. */
export function changedList(paths: readonly string[], shown = 5) {
  const named = paths.slice(0, shown).join(', ');
  return paths.length > shown ? named + ' and ' + (paths.length - shown) + ' more' : named;
}
export const offsetGuessOf = (photo: { extra?: Record<string, unknown> } | undefined) => photo?.extra?.offsetGuessed === true ? { capturedOffsetGuessed: true } : {};
/** A photo's size in pixels for the sources view, where it is known. */
export const pixelsOf = (photo: { width?: number; height?: number } | undefined) =>
  photo?.width && photo.height ? { width: photo.width, height: photo.height } : {};

const contextGuide = 'Start with docs: ["authoring-workflow"]. Use docs for topics, includeExamples for examples and includeSource for files; ' +
  'such calls return just those, without declarations, unless includeTemplate is true. ' +
  'Edit template/ in the workspace. Save book edits with apply_book_changes and verify with check_book.';

export function createAuthoringService(hooks: Hooks) {
  // Calls without a connection, such as tests, share one session for this service.
  const unattached: McpClientSession = { name: 'MCP client', session: randomUUID() };
  // The findings each agent connection was last given, by session (diagnosticsSince).
  const shownDiagnostics = new Map<string, ReadonlySet<string>>();
  let cachedCheck: { session: ProjectSession; inputs: ProjectInputCapture; result: AuthoringCheckResult } | undefined;
  let cachedTemplateHash: { session: ProjectSession; observation: string; files: string; hash: string } | undefined;
  const get = (handle: unknown) => {
    const session = hooks.session();
    if (!session || session.handle !== handle) throw new AuthoringError('PROJECT_CLOSED', 'This book is no longer open. Call list_books for current handles.');
    return session;
  };
  // The files each report was checked against (`ProjectInputCapture.files`), for calls that combine it with what they read.
  const checkedFiles = new WeakMap<AuthoringCheckResult, string>();
  const checkOnce = async (session: ProjectSession, signal: AbortSignal, request: AuthoringCheckRequest, fresh: boolean, draft?: CheckDraft,
    cacheMode: 'complete' | 'draft-base' = 'complete') => {
    signal.throwIfAborted();
    const before = await contextInputs(session.inputs, signal);
    const matches = cachedCheck?.session === session && before.inputs && cachedCheck.inputs.revision === before.inputs.revision &&
      cachedCheck.inputs.observation === before.inputs.observation;
    if (!matches) cachedCheck = undefined;
    // expectedRevision is checked before reuse. It constrains the inputs without changing a no-preview render.
    const expectedMatches = !request.expectedRevision || request.expectedRevision === before.inputs?.revision;
    const coverCheck = checksCover(request);
    // A draft can use cached declarations and defer its requested type check to the subsequent draft render.
    if (!fresh && !draft && !coverCheck && !request.preview && !request.inspect && (!request.typescript || cacheMode === 'draft-base') && expectedMatches && cachedCheck) {
      get(session.handle);
      const result = structuredClone(cachedCheck.result);
      checkedFiles.set(result, cachedCheck.inputs.files);
      return { result, watcherInvalidated: false };
    }
    if (fresh && !draft && !coverCheck) cachedCheck = undefined;
    const result = await hooks.check(session.book, request, signal, session.inputs, draft);
    get(session.handle);
    const after = await contextInputs(session.inputs, signal);
    if (before.failure !== after.failure || before.inputs?.revision !== after.inputs?.revision ||
        before.inputs?.observation !== after.inputs?.observation || result.revision !== (after.inputs?.revision ?? null)) {
      // Saved again meanwhile, with every file as it was: the report stands for the revision it names.
      if (before.inputs && after.inputs && before.inputs.files === after.inputs.files && result.revision &&
          !result.diagnostics.some(({ code }) => code === 'source-changed')) {
        checkedFiles.set(result, after.inputs.files);
        if (after.inputs.revision === result.revision) delete result.superseded;
        else result.superseded = { revision: after.inputs.revision };
        return { result, watcherInvalidated: false };
      }
      if (before.inputs && after.inputs && before.inputs.revision === after.inputs.revision &&
          before.inputs.metadataObservation === after.inputs.metadataObservation && before.inputs.observation !== after.inputs.observation) {
        return { result, watcherInvalidated: true };
      }
      throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while checking. Check again.');
    }
    // A draft result describes unsaved state and must never answer a later check of the saved book.
    if (result.state === 'ready' && after.inputs && !draft && !coverCheck && !request.inspect && !request.typescript) {
      const { image: _image, ...baseline } = result;
      cachedCheck = { session, inputs: after.inputs, result: structuredClone(baseline) };
    }
    if (after.inputs) checkedFiles.set(result, after.inputs.files);
    return { result, watcherInvalidated: false };
  };
  const checked = async (session: ProjectSession, signal: AbortSignal, request: AuthoringCheckRequest = {}, fresh = false, draft?: CheckDraft,
    cacheMode: 'complete' | 'draft-base' = 'complete') => {
    const first = await checkOnce(session, signal, request, fresh, draft, cacheMode);
    if (!first.watcherInvalidated) return first.result;
    signal.throwIfAborted();
    cachedCheck = undefined;
    const retried = await checkOnce(session, signal, request, true, draft, cacheMode);
    if (retried.watcherInvalidated) throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while checking. Check again.');
    return retried.result;
  };
  const revisionConflict = (session: ProjectSession, expected: unknown, current: string | null) => {
    // What changed since the revision the agent read, where this window still knows it (27 Nov: "Inputs changed" alone).
    const changed = typeof expected === 'string' && current ? session.inputs.changedBetween(expected, current) : undefined;
    return new AuthoringError('REVISION_CONFLICT', (changed?.length ? 'Changed since that revision: ' + changedList(changed) + '.' : 'Inputs changed.') +
      ' Inspect or check the book again before editing.', { currentRevision: current, ...(changed?.length ? { changed: changed.slice(0, 50) } : {}) });
  };
  // The book at expectedRevision still: a linked text typed in another app since changes what the book shows, not the
  // book, so it is no conflict (#414).
  const revision = async (session: ProjectSession, expected: unknown, signal: AbortSignal) => {
    const current = await session.inputs.capture({ signal });
    if (!sameBook(expected, current.revision)) throw revisionConflict(session, expected, current.revision);
    return current;
  };
  // A check's report as a tool result: one that could not be made as asked is thrown as the call's error (checkFailures).
  const completed = <Report extends Pick<AuthoringCheckResult, 'state' | 'diagnostics' | 'revision'>>(session: ProjectSession, report: Report, expected?: unknown): Report => {
    const failure = report.state === 'error' ? report.diagnostics.find(({ code }) => Object.hasOwn(checkFailures, code)) : undefined;
    if (!failure) return report;
    const code = checkFailures[failure.code];
    throw code === 'REVISION_CONFLICT' ? revisionConflict(session, expected, report.revision) : new AuthoringError(code, failure.message);
  };
  // A book whose template has no declarations cannot be planned against: the write fails with what the check found.
  const unplannable = (report: AuthoringCheckResult) => {
    const first = report.diagnostics.find(({ severity }) => severity === 'error');
    return new AuthoringError(report.checks.bundle === 'failed' ? 'TEMPLATE_COMPILE_ERROR' : 'BOOK_CHECK_FAILED',
      'The book\'s template does not load, so nothing was planned or saved' + (first ? ': ' + first.message.split('\n', 1)[0].slice(0, 300).replace(/\.?$/, '.') : '.') +
      ' Fix what check_book reports, then retry.', { diagnostics: compactDiagnostics(report.diagnostics).slice(0, 20) });
  };
  const prepareMutation = async (session: ProjectSession, expected: unknown, signal: AbortSignal) => {
    for (let attempt = 0; ; attempt++) {
      const inputs = await revision(session, expected, signal);
      const report = completed(session, await checked(session, signal, { expectedRevision: inputs.revision }, attempt > 0), expected);
      // A saved book that fails to render can still be repaired with the declarations of the template that loaded.
      const template = report.render?.template ?? report.template;
      if (!template) throw unplannable(report);
      const fresh = await loadProject(session.book.folder, hooks.cache, session.book.readOnly);
      const loaded = await revision(session, expected, signal);
      // A linked text typed in meanwhile is in `fresh` as it was read; a command never writes or plans from it (#414).
      if (loaded.observation === inputs.observation || loaded.ownObservation === inputs.ownObservation) return { inputs, report, fresh, template };
      if (attempt === 0 && loaded.revision === inputs.revision && loaded.metadataObservation === inputs.metadataObservation) {
        signal.throwIfAborted();
        cachedCheck = undefined;
        continue;
      }
      throw new AuthoringError('SOURCE_CHANGED', 'Files changed while preparing the command. Check again.');
    }
  };
  // Renders the saved book with an unsaved command batch applied. The batch is planned against the same freshly
  // loaded, revision-verified book that is rendered, with the template declarations of that revision.
  const draftCheck = async (session: ProjectSession, signal: AbortSignal, expectedRevision: string, operations: unknown,
    preview: PreviewRequest | undefined, inspect?: InspectionRequest, typescript?: boolean, cover?: true) => {
    const base = await checked(session, signal, { expectedRevision, ...(typescript ? { typescript } : {}) }, false, undefined, 'draft-base');
    // A draft may repair a saved book whose render fails, as long as its template loaded at this revision. Of the book,
    // that is, unless pages are counted: a linked text typed in meanwhile may move them.
    const target = preview?.target;
    const exact = !!target && 'page' in target && !('spread' in target);
    if (exact && base.revision && base.revision !== expectedRevision && sameBook(expectedRevision, base.revision)) {
      throw revisionConflict(session, expectedRevision, base.revision);
    }
    const template = sameBook(expectedRevision, base.revision) ? base.render?.template ?? base.template : undefined;
    if (!template) return { ...base, draft: { applied: false, committed: false } };
    const draft: CheckDraft = (book) => {
      let planned;
      try { planned = applyProjectCommands(book, template, operations, { photo: loadedPhoto(book) }); }
      catch (error) {
        if (error instanceof ProjectCommandError) throw new AuthoringError(error.code, error.message, { operationIndex: error.operationIndex });
        throw error;
      }
      let drafted;
      try { drafted = withProjectFiles(book, planned.files); }
      catch (error) { throw new AuthoringError('INVALID_OPERATION', error instanceof Error ? error.message : 'The draft is not a valid book.'); }
      let target = preview?.target;
      const resolve = (reference: string) => {
        if (!reference.startsWith('$')) return reference;
        const resolved = planned.references[reference.slice(1)];
        if (!resolved) throw new AuthoringError('REFERENCE_NOT_FOUND', 'The draft defines no batch reference ' + reference + '.');
        return resolved;
      };
      if (target && 'spread' in target) target = { ...target, spread: resolve(target.spread) };
      if (target && 'spreads' in target) target = { ...target, spreads: target.spreads.map(resolve) };
      return {
        book: drafted, preview: preview && target ? { ...preview, target } : undefined,
        inspect: inspect?.spread ? { ...inspect, spread: resolve(inspect.spread) } : inspect,
        summary: { applied: true, committed: false, changes: planned.changes, ...(planned.unchanged ? { unchanged: planned.unchanged } : {}), affectedSpreads: planned.affectedSpreads,
          ...(planned.renumbered ? { renumbered: planned.renumbered } : {}), ...(planned.affectedCover ? { affectedCover: true } : {}), references: planned.references, reflow: planned.reflow },
      };
    };
    const result = await checked(session, signal, { expectedRevision, ...(cover ? { cover } : {}),
      ...(typescript && !base.typecheck ? { typescript } : {}) }, true, draft);
    // The draft's preview is not in the request, so the check compared the book alone: by page number, the draft must
    // have been made from the exact revision. A text saved while it rendered is not in it, and is no conflict.
    if (exact && result.revision && result.revision !== expectedRevision) throw revisionConflict(session, expectedRevision, result.revision);
    // Draft commands change project data, never template code. Reuse this request's type results only after
    // the draft check verifies the same revision; changed inputs must discard them just as in checkProject.
    if (base.typecheck && sameBook(base.revision, result.revision) &&
        !result.diagnostics.some(({ code }) => code === 'source-changed' || code === 'revision-conflict')) {
      result.typecheck = base.typecheck;
      result.checks.typescript = base.checks.typescript;
      result.diagnostics.unshift(...base.diagnostics.filter(({ code }) => code.startsWith('typescript-')));
    }
    return result;
  };
  // Renders layouts with synthetic content in fixture books, one per format, from the declarations of the saved
  // revision. The saved book is checked as usual; fixture findings and images are reported separately from it.
  const fixtureCheck = async (session: ProjectSession, signal: AbortSignal, request: unknown, expectedRevision?: string,
    typescript?: boolean) => {
    const started = Date.now();
    const base = await checked(session, signal, { ...(expectedRevision ? { expectedRevision } : {}), ...(typescript ? { typescript } : {}) });
    const template = base.revision && !base.diagnostics.some(({ code }) => code === 'revision-conflict')
      ? base.render?.template ?? base.template : undefined;
    if (!template || !base.revision) return base;
    const parsed = fixtureRequestSchema.safeParse(request);
    if (!parsed.success) throw new AuthoringError('INVALID_FIXTURE_REQUEST', parsed.error.issues.map((issue) => issue.path.join('.') + ': ' + issue.message).join('\n'));
    if (parsed.data.cover) {
      const { cover, cases = [...fixtureCases] } = parsed.data;
      let plan;
      try { plan = coverFixturePlan(template, cover, cases, parsed.data); }
      catch (error) {
        if (error instanceof FixtureError) throw new AuthoringError(error.code, error.message);
        throw error;
      }
      const { format, cells, skipped, values } = plan;
      const assets = await fixtureAssets(hooks.cache);
      const results: FixtureCellReport[] = [], diagnostics: FixtureReport['diagnostics'] = [];
      let failed = 0, notIsolated = 0;
      for (const cell of cells) {
        if (Date.now() - started >= fixtureBudgetMs) {
          notIsolated++;
          results.push({ ...cellReport(cell, format, []), state: 'not-isolated', message: 'The fixture time budget ran out.' });
          continue;
        }
        const result = await checked(session, signal, { expectedRevision: base.revision }, true,
          fixtureDraft(template, format, [cell], assets, undefined, cover.pages, values));
        if (!sameBook(base.revision, result.revision) || result.diagnostics.some(({ code }) => code === 'source-changed' || code === 'revision-conflict')) {
          throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while rendering fixtures. Check again.');
        }
        const own = result.diagnostics.filter((finding) => finding.code !== 'photo-resolution-low').map((finding) => ({
          ...finding, location: { ...finding.location, cover: true as const, where: 'Fixture · ' + cell.label },
          fixture: { layout: cell.layout, case: cell.case, format },
        }));
        diagnostics.push(...own);
        const summary = cellReport(cell, format, own);
        if (result.state === 'error') {
          failed++;
          results.push({ ...summary, state: 'failed' });
        } else results.push(summary);
      }
      return { ...base, checks: { ...base.checks, fixtures: !cells.length ? 'not-run' : notIsolated ? 'failed' : 'completed' },
        fixtures: {
          cover: { interiorPages: cover.pages }, synthetic: true, committed: false, revision: base.revision,
          matrix: { layouts: [cover.layout], formats: [format], cases, ...values },
          coverage: { planned: cells.length, rendered: cells.length - failed - notIsolated, failed, notIsolated, skipped },
          cells: results, diagnostics: diagnostics.slice(0, fixtureLimits.diagnostics),
          diagnosticsTruncated: diagnostics.length > fixtureLimits.diagnostics,
          notEvaluated: ['Interior layout and page sequence.', 'Photo resolution with the book’s actual originals.', 'Print preflight.'],
        } } satisfies AuthoringCheckResult;
    }
    let plan;
    try { plan = planFixtures(template, parsed.data); }
    catch (error) {
      if (error instanceof FixtureError) throw new AuthoringError(error.code, error.message);
      throw error;
    }
    const assets = await fixtureAssets(hooks.cache);
    const reports: FixtureCellReport[] = [];
    const findings: FixtureReport['diagnostics'] = [];
    const skipped = [...plan.skipped];
    const formats: string[] = [];
    let image: AuthoringCheckResult['image'];
    let renders = 0;
    const affordable = () => renders < fixtureLimits.isolationRenders && Date.now() - started < fixtureBudgetMs;
    for (const format of plan.formats) {
      if (!plan.cells.length) break;
      if (Date.now() - started >= fixtureBudgetMs) {
        skipped.push({ format, reason: 'The fixture time budget ran out before this format; check it separately.' });
        continue;
      }
      formats.push(format);
      // Each format renders the layouts that fit it (planFixtures reports the rest as skipped).
      const fitting = plan.cells.filter((cell) => fixtureFits(template, cell.layout, format));
      const planned = plan.preview?.printFormat === format ? plan.preview : undefined;
      const preview = planned && { ...planned, cells: planned.cells.filter((cell) => fitting.some(({ spread }) => spread === cell.spread)) };
      const previewRequest = (cells: FixtureCell[]): PreviewRequest | undefined => preview && cells.length ? {
        target: { spreads: cells.map(({ spread }) => spread), columns: preview.columns },
        bounds: preview.bounds, maxEdge: preview.maxEdge, format: preview.format, guides: preview.guides, labels: preview.labels } : undefined;
      const outcome = new Map<string, FixtureCellReport>();
      const unresolved = (cells: FixtureCell[], message: string) => {
        for (const cell of cells) outcome.set(cell.spread, { ...cellReport(cell, format, []), state: 'not-isolated', message });
      };
      // `isolating` is the reason recorded for these fixtures if the budget runs out before an isolation render starts.
      // The budget is checked at every isolation render, so a slow first half cannot carry the second past the deadline.
      const run = async (cells: FixtureCell[], shown?: FixtureCell[], isolating?: string): Promise<void> => {
        if (!cells.length) return;
        signal.throwIfAborted();
        if (isolating !== undefined) {
          if (!affordable()) return unresolved(cells, isolating);
          renders++;
        }
        const result = await checked(session, signal, { expectedRevision: base.revision! }, true,
          fixtureDraft(template, format, cells, assets, previewRequest(shown ?? []), undefined, plan.values));
        if (!sameBook(base.revision, result.revision) || result.diagnostics.some(({ code }) => code === 'revision-conflict' || code === 'source-changed')) {
          throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while rendering fixtures. Check again.');
        }
        if (result.state === 'ready') {
          const found = fixtureFindings(result.diagnostics, cells, format);
          findings.push(...found);
          for (const cell of cells) outcome.set(cell.spread, cellReport(cell, format, found));
          if (result.image) image = result.image;
          return;
        }
        const failures = fixtureFindings(result.diagnostics.filter(({ code }) => code === 'layout-render-failed'), cells, format);
        if (failures.length) {
          findings.push(...failures);
          const failed = new Map(failures.map((finding) => [finding.fixture.layout + '/' + finding.fixture.case, finding.message]));
          for (const cell of cells) {
            const message = failed.get(cell.layout + '/' + cell.case);
            if (message !== undefined) outcome.set(cell.spread, { ...cellReport(cell, format, failures), state: 'failed', message });
          }
          const rest = cells.filter(({ spread }) => !outcome.has(spread));
          if (!rest.length) return;
          return run(rest, shown?.filter((cell) => rest.includes(cell)), 'Rendered together with a failing fixture; the isolation budget ran out.');
        }
        // The fixture book failed without naming a layout, for example in anchors(): bisect within the budget.
        const message = result.diagnostics[0]?.message ?? 'The fixture book could not be rendered.';
        if (cells.length === 1) {
          outcome.set(cells[0].spread, { ...cellReport(cells[0], format, []), state: 'failed', errors: 1, codes: ['fixture-render-failed'], message });
          findings.push({ code: 'fixture-render-failed', stage: 'render', severity: 'error', message,
            location: { where: 'Fixture · ' + cells[0].label }, fixture: { layout: cells[0].layout, case: cells[0].case, format } });
          return;
        }
        const reason = 'A fixture book containing this fixture failed and the isolation budget ran out: ' + message;
        const half = Math.ceil(cells.length / 2);
        await run(cells.slice(0, half), undefined, reason);
        await run(cells.slice(half), undefined, reason);
      };
      await run(fitting, preview?.cells);
      // An image is still useful when isolation removed failing fixtures from the requested sheet.
      const shown = preview?.cells.filter(({ spread }) => ['passed', 'warnings', 'errors'].includes(outcome.get(spread)?.state ?? ''));
      if (preview && !image && shown?.length && Date.now() - started < fixtureBudgetMs) {
        const result = await checked(session, signal, { expectedRevision: base.revision }, true,
          fixtureDraft(template, format, shown, assets, previewRequest(shown), undefined, plan.values));
        if (!sameBook(base.revision, result.revision)) throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while rendering fixtures. Check again.');
        if (result.state === 'ready' && result.image) image = result.image;
      }
      reports.push(...fitting.map((cell) => outcome.get(cell.spread)!));
    }
    const count = (state: FixtureCellReport['state']) => reports.filter((report) => report.state === state).length;
    const listed = mergeFormatFindings(findings);
    const report: FixtureReport = {
      synthetic: true, committed: false, revision: base.revision,
      matrix: { layouts: plan.layouts, formats, cases: plan.cases, ...plan.values },
      coverage: { planned: reports.length, rendered: reports.length - count('failed') - count('not-isolated'),
        failed: count('failed'), notIsolated: count('not-isolated'), skipped },
      cells: reports, diagnostics: listed.slice(0, fixtureLimits.diagnostics),
      diagnosticsTruncated: listed.length > fixtureLimits.diagnostics, notEvaluated: fixtureNotEvaluated,
    };
    get(session.handle);
    return { ...base, checks: { ...base.checks, fixtures: !reports.length ? 'not-run' as const : count('not-isolated') ? 'failed' as const : 'completed' as const },
      fixtures: report, ...(image ? { image } : {}) };
  };
  /** The newest retained checkpoint committed with this key, from any earlier session on this book. */
  const retainedReceipt = async (session: ProjectSession, key: string) => {
    let ledger;
    try { ledger = await readSaveLedger(session.book.folder); }
    catch (error) {
      // Without the history a retried request could commit twice, so nothing is applied.
      throw new AuthoringError('HISTORY_UNAVAILABLE', 'Could not read the book history in its ImageFlow app data folder (' +
        (error instanceof Error ? error.message : String(error)) + '). No changes were made. Make the folder and its ledger.jsonl readable and writable, then retry.');
    }
    return ledger.records.findLast((record) => record.mcp?.idempotencyKey === key);
  };
  // A renamed source as the book now names it.
  const renamed = (book: OpenProject, id: string) => {
    const entry = sourceEntries(book).find((source): source is FileSourceEntry => source.id === id && source.kind !== 'photo');
    return entry ? { source: { id, kind: entry.kind, path: entry.path } } : {};
  };
  const ledgerReplay = async (session: ProjectSession, name: string, args: Record<string, any>, record: CheckpointRecord, signal: AbortSignal) => {
    let revision: string | null = null;
    try { revision = (await session.inputs.capture({ signal })).revision; } catch { signal.throwIfAborted(); }
    const mcp = record.mcp!;
    return { state: 'ready', project: session.handle, committed: true, replayed: true, revision,
      checkpointId: record.checkpoint, requestFingerprint: mcp.requestFingerprint,
      ...(name === 'apply_book_changes'
        ? { dryRun: false, changes: mcp.changes ?? [], affectedSpreads: mcp.affectedSpreads ?? [],
          ...(mcp.affectedCover ? { affectedCover: true } : {}), references: mcp.references ?? {} }
        : name === 'rename_source' ? renamed(session.book, args.source)
        : { sources: (mcp.sources ?? []).map((id, i) => ({ id, path: args.paths[i], kind: args.kind })) }),
      notice: 'This request was already committed at ' + record.time + ' and was not applied again. The book may have changed since; inspect it before the next edit.' +
        (mcp.truncated ? ' The recorded change list was shortened.' : ''),
      history: session.history };
  };
  // Inputs that change while a call reads them, typically because the user is editing the book in the app, fail the
  // attempt with SOURCE_CHANGED (thrown, or as the source-changed diagnostic of the check a context or inspection is
  // built on). Nothing has been saved at that point, so the call is repeated once the book has been quiet for a moment
  // (API-007). Only when the inputs keep changing does the caller see the error, with the inputs that changed.
  const call = async (name: string, args: Record<string, any>, signal: AbortSignal, client: McpClientSession = unattached): Promise<Record<string, unknown>> => {
    const started = Date.now();
    for (let attempt = 1; ; attempt++) {
      let stale: string;
      try {
        const result = await dispatch(name, args, signal, client);
        const changed = (result as { diagnostics?: AuthoringDiagnostic[] }).diagnostics?.find(({ code }) => code === 'source-changed');
        if (!changed) return result;
        stale = changed.message;
      } catch (error) {
        if (!(error instanceof AuthoringError) || error.code !== 'SOURCE_CHANGED') throw error;
        stale = error.message;
      }
      if (attempt >= changedAttempts || Date.now() - started > changedBudgetMs) {
        const changed = changedInputs(args.project, started);
        throw new AuthoringError('SOURCE_CHANGED', stale.replace(/ ?(Check again|Retry for current context|Run it again for current diagnostics)\.$/, '') +
          ' The book kept changing during ' + attempt + ' attempts' + (changed.length ? ' (' + changed.join(', ') + ')' : '') +
          '. Retry when the edits in ImageFlow pause.', { attempts: attempt, ...(changed.length ? { changedInputs: changed } : {}) });
      }
      signal.throwIfAborted();
      cachedCheck = undefined;
      const inputs = hooks.session()?.inputs;
      await pause(changedBackoffMs * attempt, signal);
      await inputs?.settle(changedQuietMs, changedSettleMs, signal);
    }
  };
  const changedInputs = (handle: unknown, since: number) => {
    const session = hooks.session();
    return session && session.handle === handle ? session.inputs.changedSince(since) : [];
  };
  // The current revision when it differs from the one a dry run or draft names, with the reply fields that say so.
  const movedRevision = async (session: ProjectSession, expected: string, signal: AbortSignal) => {
    let current;
    try { current = (await session.inputs.capture({ signal })).revision; }
    catch (error) {
      // Inputs that cannot be captured are reported by the check or command itself.
      if (error instanceof ProjectRevisionError) return undefined;
      throw error;
    }
    if (current === expected) return undefined;
    // Only a linked text typed in since: the book is the one expected, and nothing needs saying.
    if (sameBook(expected, current)) return { current, reply: {} };
    return { current, reply: { revisionMoved: { expectedRevision: expected, revision: current },
      notice: 'The book changed after expectedRevision, for example through an edit in ImageFlow, so this was planned at the current revision. ' +
        'Review the result; to save, pass revision as expectedRevision.' } };
  };
  const dispatch = async (name: string, args: Record<string, any>, signal: AbortSignal, client: McpClientSession): Promise<Record<string, unknown>> => {
    if (name === 'list_books') {
      const session = hooks.session();
      if (!session) return { projects: [] };
      let current: string | null = null;
      try { current = (await session.inputs.capture({ signal })).revision; } catch { signal.throwIfAborted(); }
      const sync = hooks.syncState?.();
      return { projects: [{ project: session.handle, title: session.book.project.title, folder: session.book.folder,
        writable: !session.book.readOnly, revision: current, history: session.history, ...(sync ? { sync } : {}) }], scope: 'The currently open, authorized book. Handles expire when closed or reopened.' };
    }
    const session = get(args.project);
    if (isReferenceCall(name, args)) {
      const reference = await referenceTopics(hooks.docs, [...new Set<string>(args.docs ?? [])]);
      const examples = await templateExamples(hooks.docs, args.includeExamples);
      signal.throwIfAborted();
      return { project: session.handle, root: session.book.folder, guide: contextGuide,
        ...(args.docs?.length ? { docs: reference.docs } : {}), examples: examples.filter((example) => 'source' in example) };
    }
    if (name === 'list_book_checkpoints') {
      const ledger = await readSaveLedger(session.book.folder);
      signal.throwIfAborted();
      get(session.handle);
      const { records } = ledger;
      const matching = records.map((record, i) => ({ record, outside: changedBetween(records[i - 1]?.manifests, startOf(record)) }))
        .filter(({ record }) => !args.idempotencyKey || record.mcp?.idempotencyKey === args.idempotencyKey).reverse();
      const start = args.cursor ? matching.findIndex(({ record }) => record.checkpoint === args.cursor) + 1 : 0;
      if (args.cursor && !start) throw new AuthoringError('CURSOR_EXPIRED', 'That checkpoint is no longer retained. List again without cursor.');
      const limit: number = args.limit;
      const page = matching.slice(start, start + limit);
      return { project: session.handle, checkpoints: page.map(({ record, outside }) => checkpointView(record, outside, !!args.idempotencyKey || !!args.include?.includes('changes'))),
        nextCursor: start + limit < matching.length ? page.at(-1)!.record.checkpoint : null,
        retained: records.length, oldest: records[0]?.time ?? null,
        changedOutsideSinceLatest: records.length ? changedBetween(records.at(-1)!.manifests, ledger.current) : [],
        ...(ledger.unreadable ? { unreadable: ledger.unreadable } : {}),
        ...(args.idempotencyKey && !matching.length ? { notice: 'No retained checkpoint has this idempotencyKey. That does not show the request failed; inspect the book before submitting another edit.' } : {}) };
    }
    if (name === 'check_book') {
      if (typeof args.preview?.target?.page === 'number' && !args.expectedRevision) throw new AuthoringError('REVISION_REQUIRED', 'Page-number previews require expectedRevision; spread IDs can be used without it.');
      // Drafts follow the book like dry runs, except a page-number preview, whose page may now show another spread.
      const movedDraftCheck = async () => {
        const pageTarget = typeof args.preview?.target?.page === 'number' && !args.preview?.target?.spread;
        for (let attempt = 1; ; attempt++) {
          const moved = pageTarget ? undefined : await movedRevision(session, args.expectedRevision, signal);
          const result = await draftCheck(session, signal, moved?.current ?? args.expectedRevision, args.draft.operations, args.preview, args.inspect, args.typescript, args.cover);
          // Saved again between the look and the check: planned at the revision it has now.
          if (!pageTarget && attempt < 3 && result.diagnostics.some(({ code }) => code === 'revision-conflict')) continue;
          return moved && sameBook(moved.current, result.revision) ? { ...result, ...moved.reply } : result;
        }
      };
      const report = completed(session, args.fixtures
        ? await fixtureCheck(session, signal, args.fixtures, args.expectedRevision, args.typescript)
        : !args.draft
          ? await checked(session, signal, { expectedRevision: args.expectedRevision, preview: args.preview, ...(args.cover ? { cover: args.cover } : {}),
            ...(args.inspect ? { inspect: args.inspect } : {}), ...(args.typescript !== undefined ? { typescript: args.typescript } : {}) }, true)
          : await movedDraftCheck(), args.expectedRevision);
      // What changed since this connection's last look at the saved book. A draft or fixtures describe another book:
      // their findings are listed in full, and not remembered.
      const every = !!args.include?.includes('occurrences'), other = !!args.draft || !!args.fixtures;
      const once = diagnosticsSince(shownDiagnostics, client.session, compactDiagnostics(report.diagnostics, every),
        { full: every || other, remember: !other });
      const diagnostics = once.diagnostics;
      // The photos of an inspected spread with their pixels and ppi; measured by the render, or estimated (API-021, 26 Nov).
      const inspection = report.render?.inspection && inspectionPrints(report.render.inspection, loadedPhoto(session.book));
      const { template: _template, render: rendered, ...rest } = report;
      const render = rendered && inspection ? { ...rendered, inspection } : rendered;
      if (args.includeTemplate) return { ...report, ...(render ? { render } : {}), diagnostics, ...('diagnosticsUnchanged' in once ? { diagnosticsUnchanged: once.diagnosticsUnchanged } : {}) };
      // Keep full declarations in the internal check cache for planning and context, not in every agent reply.
      const full = { ...rest, diagnostics, ...('diagnosticsUnchanged' in once ? { diagnosticsUnchanged: once.diagnosticsUnchanged } : {}) };
      const compact = full.fixtures ? { ...full, fixtures: compactFixtures(full.fixtures) } : full;
      if (!render) return compact;
      return { ...compact, render: compactRender(render, report, args) };
    }
    if (name === 'inspect_book' && args.view === 'elements') {
      const report = completed(session, await checked(session, signal, { inspect: { spread: args.spread, cover: args.cover, page: args.page, box: args.box, element: args.element,
        offset: args.offset, limit: args.limit } }));
      // Findings this connection was given already are counted, not listed again (API-005).
      return { project: session.handle, revision: report.revision, ...(report.superseded ? { superseded: report.superseded } : {}), state: report.state,
        ...diagnosticsSince(shownDiagnostics, client.session, compactDiagnostics(report.diagnostics)),
        checks: report.checks, ...(report.render?.inspection && inspectionPrints(report.render.inspection, loadedPhoto(session.book))) };
    }
    if (name === 'get_authoring_context' || name === 'inspect_book') {
      const report = await checked(session, signal);
      const folder = session.book.folder;
      const before = await contextInputs(session.inputs, signal);
      // Saved again since the check, with every file as it was: the declarations are the template's still, and the rest is read now.
      const savedSince = report.revision !== (before.inputs?.revision ?? null);
      if (savedSince && !(report.revision && before.inputs && checkedFiles.get(report) === before.inputs.files)) {
        throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while preparing context. Check again.');
      }
      const revisions = { revision: before.inputs?.revision ?? null, ...(savedSince ? { checkedRevision: report.revision } : {}) };
      const reportedFailure = report.diagnostics.find(({ code }) => ['source-missing', 'source-outside-project', 'source-unreadable'].includes(code));
      if (before.failure && reportedFailure && before.failure !== JSON.stringify([reportedFailure.code, reportedFailure.location?.path])) {
        throw new AuthoringError('SOURCE_CHANGED', 'Unavailable inputs changed after checking. Check again.');
      }
      const readDocuments = () => Promise.allSettled([
        readProjectDocument(folder, 'project.json'), readProjectDocument(folder, 'photos.json'),
      ]);
      const documents = await readDocuments();
      const project = documents[0].status === 'fulfilled' ? documents[0].value.document : undefined;
      const photos = documents[1].status === 'fulfilled' ? documents[1].value.document : undefined;
      const diagnostics: AuthoringDiagnostic[] = compactDiagnostics(report.diagnostics).map((diagnostic) => ({ ...diagnostic,
        ...(diagnostic.location ? { location: { ...diagnostic.location } } : {}) }));
      function unavailable(error: unknown, path: string) {
        if (error instanceof AuthoringError && error.code === 'SOURCE_CHANGED') throw error;
        const message = error instanceof Error ? error.message : String(error);
        const existing = diagnostics.find((diagnostic) => diagnostic.message === message);
        if (existing) existing.location = { ...existing.location, path };
        else diagnostics.push({ code: 'context-input-unavailable', stage: 'project', severity: 'error', message, location: { path } });
      }
      for (const [index, document] of documents.entries()) {
        if (document.status === 'rejected') unavailable(document.reason, index === 0 ? 'project.json' : 'photos.json');
      }
      const template = report.render?.template ?? report.template;
      // The declarations are those of the format that was checked: in another one, the book is checked again.
      // A book without a saved format, or with one the template no longer has, is in the template's own, usually the first.
      const formats = Object.keys(template?.formats ?? {});
      const savedFormat = project?.format && formats.includes(project.format) ? project.format : formats[0];
      if (savedSince && template && formats.length && savedFormat !== template.formatId) {
        throw new AuthoringError('SOURCE_CHANGED', 'The format changed while preparing context. Check again.');
      }
      // This is the library's authored-file hash, not the saved provenance or a source-file/revision digest.
      // Reconcile the library's complete file set: revision capture skips e.g. *.tmp files that the library hashes.
      const observed = await Promise.allSettled([templateObservation(folder, signal)]);
      const observation = observed[0].status === 'fulfilled' ? observed[0].value : undefined;
      const reuseHash = observation && before.inputs && cachedTemplateHash?.session === session &&
        cachedTemplateHash.observation === before.inputs.observation && cachedTemplateHash.files === observation.key;
      const hashes = await Promise.allSettled([observed[0].status === 'rejected' ? Promise.reject(observed[0].reason)
        : reuseHash ? Promise.resolve(cachedTemplateHash!.hash) : templateHash(join(folder, 'template'), observed[0].value.files, signal)]);
      signal.throwIfAborted();
      if (hashes[0].status === 'rejected') unavailable(hashes[0].reason, 'template');
      const currentHash = hashes[0].status === 'fulfilled' ? hashes[0].value : null;
      const matchesSavedHash = project?.template.hash && currentHash ? project.template.hash === currentHash : null;
      const templateIdentity = {
        saved: project?.template ?? null,
        current: { id: template?.id ?? null, version: template?.version ?? null, hash: currentHash,
          ...(template?.basedOn ? { basedOn: template.basedOn } : {}) },
        matchesSavedHash,
        // What a mismatch means, which agents asked for (API-004), and how a fork tells itself apart (API-003).
        ...(matchesSavedHash === false ? { notice: 'The template files differ from the library template this book was made from (saved). ' +
          'That is expected once template/ has been edited: the book renders and exports its own copy, and nothing updates saved.hash, which records where the template came from.' +
          (template?.id === project?.template.id && !template?.basedOn ? ' If the template is now a fork, give it an id of its own and name the original as basedOn: { id, version }, so it is not mistaken for an outdated copy.' : '') } : {}),
      };
      let result: Record<string, unknown>;
      let verifySources: (() => Promise<void>) | undefined;
      if (name === 'get_authoring_context') {
        const sources: Record<string, { text: string; sha256: string; truncated: boolean }> = {};
        const requested: string[] = args.includeSource ?? [];
        const readSources = () => Promise.allSettled(requested.map((path) => contextSource(folder, path, signal)));
        const sourceResults = await readSources();
        for (const [index, source] of sourceResults.entries()) {
          if (source.status === 'rejected') unavailable(source.reason, requested[index]);
          else {
            const { observation: _observation, ...content } = source.value;
            sources[requested[index]] = content;
          }
        }
        const files = await Promise.allSettled([contextTemplateFiles(folder)]);
        if (files[0].status === 'rejected') unavailable(files[0].reason, 'template');
        verifySources = async () => {
          if (settledState(sourceResults) !== settledState(await readSources()) ||
              settledState(files) !== settledState(await Promise.allSettled([contextTemplateFiles(folder)]))) {
            throw new AuthoringError('SOURCE_CHANGED', 'Sources changed while preparing context. Check again.');
          }
        };
        const reference = await referenceTopics(hooks.docs, [...new Set<string>(args.docs ?? [])]);
        const types = hooks.authoringTypes?.();
        const sdkState = types ? await authoringSnapshotState(join(folder, 'template'), types).catch(() => undefined) : undefined;
        const examples = await templateExamples(hooks.docs, args.includeExamples);
        // A call for topics, examples or sources returns just those (API-001): the declarations, file list, topic list
        // and capabilities it would repeat are tens of kilobytes the agent already has from its first call.
        // One for topics or examples alone never comes here (isReferenceCall).
        const requestedOnly = !args.includeTemplate && !!args.includeSource?.length;
        if (requestedOnly) {
          result = { project: session.handle, ...revisions, root: session.book.folder, guide: contextGuide,
            templateIdentity, diagnostics, checks: report.checks, sources,
            ...(args.docs?.length ? { docs: reference.docs } : {}),
            examples: examples.filter((example) => 'source' in example) };
        } else result = {
          project: session.handle, ...revisions, root: session.book.folder, guide: contextGuide,
          template, templateIdentity, diagnostics, checks: report.checks, sources,
          templateFiles: files[0].status === 'fulfilled' ? files[0].value : [],
          topics: reference.topics,
          ...(args.docs?.length ? { docs: reference.docs } : {}),
          examples,
          ...(sdkState ? { sdk: { snapshot: sdkState, ...(sdkState === 'stale' ? { notice: 'template/.imageflow-sdk is from an earlier ImageFlow version and lacks newer API declarations, so editor tooling may flag code that renders fine. Type checks here use the installed SDK. Call rebuild_dependencies to refresh it.' } : {}) } } : {}),
          capabilities: { commands: true, dryRun: true, batchReferences: '$alias', sharedUndo: true, preview: ['page', 'spread', 'picker'],
            maxPreviewEdge: 1600, typescript: true, printPreflight: false, draftPreview: true, contactSheets: true,
            fixtures: { cases: [...fixtureCases], maxLayouts: fixtureLimits.layouts, maxFormats: fixtureLimits.formats,
              maxFixturesPerFormat: fixtureLimits.cellsPerFormat, maxPreviewFixtures: fixtureLimits.previewCells },
            pageAddressing: true, pagePairInsertion: true, elementInspection: true, detailPreviews: true, maxContactSheetSpreads: 12,
            // The supported features are the baseline and its `extensions`: one list in full repeated the other (#136 budget).
            templateApi: { contract: 1, baseline: [...contract1Capabilities],
              extensions: [...templateCapabilities].filter((name) => !(contract1Capabilities as readonly string[]).includes(name)), exports: [...runtimeExports] },
            diagnostics: 'Codes, locations, measurements and suggested fixes.',
            // Short: the starter book's context has a size budget (smoke-mcp-context).
            draftProtection: 'An open editor blocks saves that touch its spread or page, book-wide changes and imports (EDIT_IN_PROGRESS). Dry runs and checks read saved inputs.',
            imports: 'Copy files to inbox/, then call import_sources. One Undo step.',
            idempotency: 'Replay up to 1000 successful requests per open handle. After reopening, the same request returns its retained checkpoint. Find keys with list_book_checkpoints.' },
        };
      } else {
        // Named photos are listed together, up to the 48 a sheet shows; other lists in pages of 30.
        const offset = args.offset ?? 0, limit = args.limit ?? args.photos?.length ?? 30;
        const sequence = template && project && pageSequence(project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), template.format);
        const labels = project?.spreads.map((_, i) => pageLabel(sequence?.spreads[i].page ?? {})) ?? [];
        const sourcePlaces = (places: import('../src/editing').SourcePlace[] = []) => places.map(({ cover, spread, pages }) =>
          cover ? { cover, pages } : { spread, pages });
        const view: string = args.view;
        const coverFormat = template?.coverFormats && Object.hasOwn(template.coverFormats, template.formatId) &&
          (!project?.format || !Object.keys(template.formats).length || project.format === template.formatId)
          ? template.coverFormats[template.formatId] : undefined;
        const cover = template && sequence ? resolveCover({ interior: template.format, cover: coverFormat }, sequence.count) : undefined;
        // The cover the app shows: a format that offers one always has it, empty until it is filled, though the saved file
        // may not hold it yet (withDefaultCover). An agent sees what the app shows; its commands start from this cover too.
        const savedCover = project && template ? withDefaultCover(project, template).cover : project?.cover;
        const availableCover = cover?.status === 'unavailable' ? undefined : cover;
        const coverLayouts = availableCover && template ? coverLayoutsFor(template.coverLayouts, template.formatId) : {};
        const coverLayout = savedCover && Object.hasOwn(coverLayouts, savedCover.definition) ? coverLayouts[savedCover.definition] : undefined;
        const usage = project ? sourceUsage(project, labels, template?.spreads, Object.keys(coverLayout?.boxes ?? {})) : { photo: {}, text: {} };
        if (view === 'cover' && !availableCover && !savedCover) {
          throw new AuthoringError('COVER_UNAVAILABLE', 'The active format has no exterior cover.');
        }
        // Named as in a preview target: an ID, or how only one starts. One that names none is an error, not an empty list.
        const inspected = project && args.spread ? spreadByPrefix(project.spreads.map(({ id }) => id), args.spread) : undefined;
        let records: Record<string, unknown>[] = view === 'sources' ? [
          // Capture time, location and camera come from the loaded photo file, next to what photos.json records.
          ...Object.entries(photos ?? {}).map(([id, source]) => ({ kind: 'photo', id, ...source, ...captureOf(session.book.photos.get(id) ?? session.book.unavailablePhotos?.[id]),
            // The original's size in pixels, where it is known (API-021, 26 Nov).
            ...pixelsOf(session.book.photos.get(id) ?? session.book.unavailablePhotos?.[id]),
            ...offsetGuessOf(session.book.photos.get(id) ?? session.book.unavailablePhotos?.[id]), usage: sourcePlaces(usage.photo[id]) })),
          ...Object.entries(project?.texts ?? {}).map(([id, path]) => ({ kind: 'text', id, path: sourcePath(path), linked: sourceLinked(path), usage: sourcePlaces(usage.text[id]) })),
          ...Object.entries(project?.files ?? {}).map(([id, path]) => ({ kind: 'file', id, path: sourcePath(path), linked: sourceLinked(path) })),
        ] : view === 'cover' ? (savedCover ? [savedCover] : [])
          : project?.spreads.filter((spread) => !inspected || spread.id === inspected).map((spread) => ({ ...omitDefinition(spread),
          // A sheet shown as pages displays pages.left/right.definition. Its own definition only names the spread-wide
          // layout a merge restores, so it is not reported as `definition`, which reads as what is shown (F-017).
          ...(spread.split ? { restoreDefinition: spread.definition } : { definition: spread.definition }),
          page: sequence?.spreads[project.spreads.findIndex(({ id }) => id === spread.id)].page,
          kept: template ? inspectedKept(spread, template.spreads) : [],
          // Photo sets (issue 423), for a spread whose shown layouts declare one: each with its items in order.
          ...((photoSets) => photoSets.length ? { photoSets } : {})(template ? inspectedSets(spread, template.spreads) : []),
          ...(view === 'parameters' && template ? spread.split ? {
            pageDeclarations: Object.fromEntries(['left', 'right'].map(side => [side,
              template.spreads[spread.pages?.[side as 'left' | 'right']?.definition ?? ''] ?? null])),
          } : { declarations: template.spreads[spread.definition] } : {}),
        })) ?? [];
        // The summary is the book at a glance: its spreads are counted, and listed by the spreads view.
        // Sources are counted per kind, and can be listed one kind at a time.
        const counts = view === 'sources' ? { photo: 0, text: 0, file: 0, ...Object.fromEntries(['photo', 'text', 'file'].map((kind) =>
          [kind, records.filter((record) => (record as { kind?: string }).kind === kind).length])) } : undefined;
        const choosing = view === 'sources' && (args.photos || args.unplaced || args.captured || args.sheet);
        const kind = choosing ? 'photo' : args.kind;
        if (view === 'sources' && kind) records = records.filter((record) => (record as { kind?: string }).kind === kind);
        if (choosing) records = chosenPhotos(records as PhotoRecord[], args);
        const listed = view === 'summary' ? {} : { offset, items: records.slice(offset, offset + limit), nextOffset: offset + limit < records.length ? offset + limit : null,
          ...(counts ? { counts } : {}) };
        const shown = records.slice(offset, offset + limit) as PhotoRecord[];
        const image = choosing && args.sheet && shown.length
          ? await photoSheet(session.book, shown.map(({ id, captured }) => ({ id, captured: captured?.dateTime })), args.sheet, signal) : undefined;
        result = { project: session.handle, ...revisions, title: project?.title, format: project?.format, templateIdentity,
          pages: savedSince ? sequence?.count : report.render?.pages, total: records.length, ...listed,
          ...((view === 'summary' || view === 'cover') && (availableCover || savedCover) ? {
            cover: { ...(availableCover ?? { status: 'unavailable', reason: 'The active format has no exterior cover.' }),
              layout: savedCover?.definition ?? null, ...(view === 'cover' ? { artwork: savedCover ?? null } : {}) },
          } : {}),
          ...(image ? { image } : {}),
          ...(view === 'parameters' ? { document: { values: project?.params, declarations: template?.parameters } } : {}),
          ...diagnosticsSince(shownDiagnostics, client.session, diagnostics, { remember: false }), checks: report.checks, history: session.history };
      }
      await verifySources?.();
      const observedAfter = await Promise.allSettled([templateObservation(folder, signal)]);
      signal.throwIfAborted();
      // A complete input capture supplies the content/race guard below. Keep the second byte read for recovery.
      const hashesAfter = before.inputs ? hashes : await Promise.allSettled([templateHash(join(folder, 'template'), undefined, signal)]);
      signal.throwIfAborted();
      if (settledState(observed) !== settledState(observedAfter) || settledState(hashes) !== settledState(hashesAfter)) {
        throw new AuthoringError('SOURCE_CHANGED', 'Template files changed while inspecting. Retry for current context.');
      }
      const documentsAfter = await readDocuments();
      const after = await contextInputs(session.inputs, signal);
      // The book and the files it reads, not linked texts: those are not read here, and one typed in meanwhile (#414)
      // changes nothing this returns. The manifests' bytes are compared above.
      if (!sameDocuments(documents, documentsAfter) || before.failure !== after.failure ||
          before.inputs?.book !== after.inputs?.book || before.inputs?.files !== after.inputs?.files) {
        throw new AuthoringError('SOURCE_CHANGED', 'Inputs changed while inspecting. Retry for current context.');
      }
      get(session.handle);
      if (currentHash && observation && after.inputs) {
        cachedTemplateHash = { session, observation: after.inputs.observation, files: observation.key, hash: currentHash };
      } else cachedTemplateHash = undefined;
      if (name === 'inspect_book' && args.view === 'summary') {
        const activeEditor = hooks.activeEditor?.();
        if (activeEditor) result.activeEditor = activeEditor;
        const sync = hooks.syncState?.();
        if (sync) result.sync = sync;
      }
      // Sure to be sent now: later replies on this connection count from these findings. Context lists every one.
      rememberFindings(shownDiagnostics, client.session, diagnostics);
      return result;
    }
    if (name === 'rebuild_dependencies') {
      if (session.book.readOnly) throw new AuthoringError('READ_ONLY', 'This book is read-only. Use File → New Book… in ImageFlow to make an editable copy, then call list_books for its handle.');
      if (!hooks.dependencies) throw new Error('Rebuilding dependencies is not set up.');
      try { return { project: session.handle, ...await hooks.dependencies(signal) }; }
      catch (error) {
        if (error instanceof DependencyInstallError) throw new AuthoringError(error.code.toUpperCase().replaceAll('-', '_'), error.message);
        throw error;
      }
    }
    if (name === 'resolve_sync_conflicts') {
      if (session.book.readOnly) throw new AuthoringError('READ_ONLY', 'This book is read-only. Use File → New Book… in ImageFlow to make an editable copy, then call list_books for its handle.');
      if (!hooks.resolveSyncConflicts) throw new AuthoringError('SYNC_UNAVAILABLE', 'Sync conflict resolution is not available.');
      return await hooks.resolveSyncConflicts(args as McpToolArguments['resolve_sync_conflicts'], signal);
    }
    // What is left are the writes: apply_book_changes, import_sources and rename_source.
    if (name !== 'apply_book_changes' && name !== 'import_sources' && name !== 'rename_source') throw new Error('Unhandled authoring tool ' + name + '.');
    if (session.book.readOnly) throw new AuthoringError('READ_ONLY', 'This book is read-only. Use File → New Book… in ImageFlow to make an editable copy, then call list_books for its handle.');
    const request = JSON.stringify({ name, ...args });
    // A dry run saves nothing and has no receipt, so it consults neither this session's receipts nor the book history.
    const receipt = args.dryRun ? undefined : session.receipts.get(args.idempotencyKey);
    if (receipt) {
      if (receipt.request !== request) throw new AuthoringError('IDEMPOTENCY_CONFLICT', 'This key was already used for a different request.');
      return { ...receipt.result, replayed: true };
    }
    const fingerprint = requestFingerprint(name, args);
    // A key committed in an earlier session on this book is answered before its revision precondition, which the
    // committed request itself changed.
    if (!args.dryRun) {
      const retained = await retainedReceipt(session, args.idempotencyKey);
      signal.throwIfAborted();
      if (retained) {
        // A request an earlier beta committed is recorded under the tool's former name, with the fingerprint of that name.
        const recorded = retained.mcp!.tool;
        const same = recorded === name ? retained.mcp!.requestFingerprint === fingerprint
          : mcpFormerToolNames[recorded] === name && retained.mcp!.requestFingerprint === requestFingerprint(recorded, args);
        if (!same) {
          throw new AuthoringError('IDEMPOTENCY_CONFLICT', 'This key was already used for a different request in this book.', { checkpointId: retained.checkpoint });
        }
        return await ledgerReplay(session, name, args, retained, signal);
      }
    }
    if (!args.dryRun && session.receipts.size >= 1000) throw new AuthoringError('SESSION_LIMIT', 'This book has taken 1000 write requests since it was opened. Close and reopen it for a new handle.');
    const checkpoint: SaveCheckpoint = { origin: 'mcp', label: name === 'apply_book_changes' ? args.label : name === 'rename_source' ? 'Rename source' : 'Import sources',
      mcp: { tool: name as 'apply_book_changes' | 'import_sources' | 'rename_source', idempotencyKey: args.idempotencyKey, requestFingerprint: fingerprint, session: client.session, client: client.name } };
    const commit = async (save: () => Promise<unknown>) => {
      try { return { value: await save() }; }
      catch (error) {
        if (!(error instanceof CommittedProjectSaveError)) throw error;
        const result = { state: 'error', project: session.handle, committed: 'pending', revision: null,
          checkpointId: checkpoint.id ?? null, requestFingerprint: fingerprint,
          error: { code: 'SAVE_RECOVERY_REQUIRED', message: error.message } };
        session.receipts.set(args.idempotencyKey, { request, result });
        hooks.recovery(error.message);
        return { recovery: result };
      }
    };
    // A dry run saves nothing, so a book changed since expectedRevision is planned at its current revision and the
    // reply says so, instead of failing with REVISION_CONFLICT (API-007). A commit still requires the exact revision.
    const moved = name === 'apply_book_changes' && args.dryRun ? await movedRevision(session, args.expectedRevision, signal) : undefined;
    const { inputs, fresh, template } = await prepareMutation(session, moved?.current ?? args.expectedRevision, signal);
    signal.throwIfAborted();
    let result: Record<string, unknown>;
    if (name === 'apply_book_changes') {
      let planned;
      try { planned = applyProjectCommands(fresh, template, args.operations, { photo: loadedPhoto(fresh) }); }
      catch (error) {
        if (error instanceof ProjectCommandError) throw new AuthoringError(error.code, error.message, { operationIndex: error.operationIndex });
        throw error;
      }
      result = { state: 'ready', project: session.handle, revision: inputs.revision, changes: planned.changes,
        ...(planned.unchanged ? { unchanged: planned.unchanged } : {}), affectedSpreads: planned.affectedSpreads, ...(planned.renumbered ? { renumbered: planned.renumbered } : {}),
        references: planned.references, reflow: planned.reflow,
        ...(planned.affectedCover ? { affectedCover: true } : {}),
        committed: !args.dryRun, dryRun: !!args.dryRun };
      if (args.dryRun) return moved ? { ...result, ...moved.reply } : result;
      Object.assign(checkpoint.mcp!, { changes: planned.changes, affectedSpreads: planned.affectedSpreads, references: planned.references,
        ...(planned.affectedCover ? { affectedCover: true } : {}) });
      const saved = await commit(() => session.save(planned.files, args.label, fresh, checkpoint, planned.removedSources));
      if (saved.recovery) return saved.recovery;
    } else if (name === 'rename_source') {
      const entry = sourceEntries(fresh).find((source) => source.id === args.source);
      if (!entry) throw new AuthoringError('SOURCE_NOT_FOUND', 'The book has no source ' + args.source + '. List them with inspect_book view sources.');
      if (entry.kind === 'photo') throw new AuthoringError('INVALID_RENAME', 'A photo is named by its title. Change it with set_photo_metadata.');
      // The app always supplies these hooks; a service set up without one, as in a test, has nothing to call.
      const rename = hooks.rename;
      if (!rename) throw new Error('Renaming sources is not set up.');
      checkpoint.mcp!.sources = [entry.id];
      let next: OpenProject | undefined;
      const saved = await commit(async () => {
        try { next = await rename(entry.key, args.name, fresh, checkpoint); }
        catch (error) {
          if (error instanceof CommittedProjectSaveError || error instanceof AuthoringError) throw error;
          throw new AuthoringError('INVALID_RENAME', error instanceof Error ? error.message : String(error));
        }
      });
      if (saved.recovery) return saved.recovery;
      // The same name: nothing was saved, so there is no checkpoint and the key stays free.
      if (next === fresh) return { state: 'ready', project: session.handle, committed: false, revision: inputs.revision, ...renamed(fresh, entry.id),
        notice: 'The source already has this name. Nothing was changed.' };
      result = { state: 'ready', project: session.handle, committed: true, revision: null, ...renamed(next!, entry.id) };
    } else {
      // HEIC photos where macOS decodes them here (#328).
      const extensions = args.kind === 'photo' ? importablePhotoExtensions(photoExtensions) : new Set(args.kind === 'markdown' ? ['.md'] : args.accept);
      const paths: string[] = [];
      let size = 0;
      for (const path of args.paths as string[]) {
        const source = await contained(fresh.folder, path, ['inbox']);
        if (paths.includes(source)) throw new AuthoringError('DUPLICATE_IMPORT', 'Each import source must appear only once, including paths that resolve to the same file.');
        const info = await stat(source);
        if (!info.isFile() || !extensions.has(extname(source).toLowerCase())) throw new AuthoringError('INVALID_IMPORT',
          'Every selected file must match the requested import kind.' + (args.kind === 'photo' && isHeic(source) ? ' ' + heicAdvice : ''));
        size += info.size;
        if (size > 100 * 1024 * 1024) throw new AuthoringError('IMPORT_TOO_LARGE', 'Import batches are limited to 100 MB.');
        paths.push(source);
      }
      signal.throwIfAborted();
      let imported: { imported: string[] } | undefined;
      const saved = await commit(async () => { imported = await hooks.import({ kind: args.kind, accept: args.accept }, paths, fresh, checkpoint); });
      if (saved.recovery) return saved.recovery;
      result = { state: 'ready', project: session.handle, committed: true, revision: null,
        sources: imported!.imported.map((id, i) => ({ id, path: args.paths[i], kind: args.kind })) };
    }
    // Commit acknowledgement survives a disconnected client; retries cannot repeat a successful batch.
    result.revision = null;
    result.checkpointId = checkpoint.id ?? null;
    result.requestFingerprint = fingerprint;
    session.receipts.set(args.idempotencyKey, { request, result });
    hooks.changed(session.book);
    try { result.revision = (await session.inputs.capture()).revision; }
    catch { result.notice = 'The edit was committed, but files changed before a new revision could be captured. Check the book again.'; }
    result.history = session.history;
    return result;
  };
  return call;
}
