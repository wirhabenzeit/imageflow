// A book the app itself edits (docs/decisions/0018): Swift's BookSession is its only writer, and this service follows
// it. The book is loaded read-only from its own folder, without the writer lock and without finishing a save or a sync
// pull found cut off there, and every committed edit arrives as the new bytes of project.json and photos.json
// (`followBook`), which replace the ones in memory. Nothing here writes into the book's folder.
//
// These are the rules of that mode; backend.ts applies them.
import { readFile, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { parseProjectDocument } from '../../desktop/project';
import type { CompiledTemplate, OpenProject } from '../../desktop/project';
import { fileSourceOf, sourceEntries } from '../../src/source-locations';
import type { ProjectFiles } from '../../src/project';
import type { ServiceParams } from '../../src/service-protocol';
import type { Typecheck } from '../../desktop/typecheck';
import type { HandedPictures } from './handed-pictures';

/** What `openBook` opens such a book with. */
export type Follow = {
  folder: string;
  /** What the user allowed the book on this Mac, as the app keeps it (`approvals.json`). Without it, nothing. */
  approvals?: string;
  /** The photos, where the app reads them and hands them over. */
  pictures?: HandedPictures;
  /** The template as the app compiled it (`readTemplateBundle`). Without it the service bundles the one in the folder. */
  templateBundle?: string;
  /** The template may reach the sites it declares, as the app decided. */
  reachesSites?: boolean;
};

/** What the app hands over after an edit. */
export type FollowRequest = { revision: string; order?: number; project: string; photos: string; approvals?: string; reload?: boolean; templateBundle?: string; reachesSites?: boolean };

export type Manifests = OpenProject['manifests'];

// The render routes, the preview URLs and the picture cache's take 36 characters of these (backend.ts fetchRender). A
// lower-case UUID is what both BookRevision (mac/Sources/Book) and this service make.
const revisionShape = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** Reads a follow after `before`. Throws, saying what is wrong, for one that cannot be shown; the book followed so far
 *  then stays. */
export function readFollow(request: FollowRequest, before?: Pick<OpenProject, 'manifests' | 'photoIndex'>): { revision: string; order?: number; manifests: Manifests; files: ProjectFiles } {
  const { revision, order, project, photos } = request ?? {};
  if (typeof revision !== 'string' || !revisionShape.test(revision)) throw new Error('A revision to follow must be a lower-case UUID.');
  if (order !== undefined && !Number.isSafeInteger(order)) throw new Error('The order of a follow must be a whole number.');
  if (typeof project !== 'string' || typeof photos !== 'string') throw new Error('A follow needs project.json and photos.json.');
  const manifests = { 'project.json': Buffer.from(project), 'photos.json': Buffer.from(photos) };
  // Most edits leave photos.json, the larger one in a book with many photos, as it was.
  const samePhotos = before && manifests['photos.json'].equals(before.manifests['photos.json']);
  return { revision, order, manifests, files: {
    project: parseProjectDocument('project.json', manifests['project.json']),
    photoIndex: samePhotos ? before.photoIndex : parseProjectDocument('photos.json', manifests['photos.json']),
  } };
}

/** A template the app compiled, from the file its cache keeps it in (mac/Sources/TemplateCompiler/TemplateBundleFile.swift):
 *  a line with a digest, which the app has checked, a line of JSON, and the bytes of the files one after the other. */
export async function readTemplateBundle(path: string): Promise<CompiledTemplate> {
  const bytes = await readFile(path), start = bytes.indexOf('\n') + 1, end = bytes.indexOf('\n', start);
  const { files, urls, pictureScopes, warnings, templateHash } = JSON.parse(bytes.toString('utf8', start, end)) as {
    files: { name: string; size: number }[]; urls: Record<string, string>; pictureScopes: Record<string, string>; warnings: string[]; templateHash?: string;
  };
  let at = end + 1;
  const contents = new Map(files.map(({ name, size }) => [name, bytes.subarray(at, at += size)]));
  if (at !== bytes.length) throw new Error('The compiled template cannot be read.');
  return { assets: { files: contents, urls, pictureScopes, ...(warnings.length ? { warnings } : {}) }, ...(templateHash ? { templateHash } : {}) };
}

export type GivenTypes = NonNullable<ServiceParams<'checkBook'>['types']>;

/** What the app found in the types of the template, as the type check of `checkProject` (desktop/typecheck.ts) answers it. */
export function givenTypes({ findings, total }: GivenTypes): Typecheck {
  const diagnostics = findings.map(({ code, message, typescriptCode, path, line, column }) => ({
    code, stage: 'template' as const, severity: 'error' as const, message, ...(typescriptCode === undefined ? {} : { details: { typescriptCode } }),
    ...(path === undefined ? {} : { location: { path, ...(line === undefined ? {} : { line, column }) } }),
  }));
  return async () => ({ diagnostics, files: [], totalDiagnostics: total, truncated: total > findings.length, elapsedMs: 0 });
}

/**
 * Whether `next` names a source the loaded book has not read: a new one, one whose reference points elsewhere now, or
 * one that came back by Undo (what was loaded of a removed source goes with it, `withProjectFiles`). Its picture, text
 * or file must then be read from the disk. A text's dialect is not where it is, so a change of it alone reads nothing.
 */
export function namesUnreadSource(loaded: ProjectFiles, next: ProjectFiles) {
  const places = new Map(sourceEntries(loaded).map((entry) => [entry.key as string, placeOf(entry)]));
  return sourceEntries(next).some((entry) => places.get(entry.key) !== placeOf(entry));
}

/** Whether a file inside the book that the load found missing is there now: the app may hand over a new source before the
 *  save that brings its file. One that stays missing, or that is there and cannot be read, does not load the book at
 *  every edit. `handed`: the app says how the photos are, also when one comes. */
export async function missingFileCame(loaded: Pick<OpenProject, 'folder' | 'project' | 'photoIndex' | 'sources'>, handed = false) {
  const missing = sourceEntries(loaded).flatMap((entry) => {
    const file = handed && entry.kind === 'photo' ? undefined : fileSourceOf(entry);
    return file && !file.linked && loaded.sources?.[entry.key]?.state === 'missing' ? [join(loaded.folder, file.path)] : [];
  });
  return (await Promise.all(missing.map((path) => stat(path).then((found) => found.isFile(), () => false)))).includes(true);
}

const placeOf = (entry: ReturnType<typeof sourceEntries>[number]) =>
  JSON.stringify(entry.kind === 'photo' ? entry.locator : [entry.path, entry.linked]);

// What a followed book answers. Anything else is refused, so an operation added later does not write by default.
const reads: Record<string, true | readonly string[]> = {
  currentProject: true, renderData: true, editorNetwork: true, requestBookStatus: true,
  assets: true, bookInfo: true, export: true, check: true, follow: true, pictures: true,
  sidebar: ['state'], layouts: ['state'], inspector: ['state'],
  // Asking Lightroom Classic or opening it changes nothing.
  source: ['lightroom-state', 'lightroom-selection', 'show-lightroom', 'launch'],
};

/** Why a followed book does not answer this call, or undefined when it does. */
export function followerRefusal(method: string, args: readonly unknown[]): string | undefined {
  const allowed = Object.hasOwn(reads, method) ? reads[method] : undefined;
  const op = (args[0] as { op?: unknown } | null | undefined)?.op;
  if (allowed === true || (typeof op === 'string' && allowed?.includes(op))) return undefined;
  return 'The document service only follows this book: the app makes its changes (' + method + (typeof op === 'string' ? ' ' + op : '') + ').';
}
