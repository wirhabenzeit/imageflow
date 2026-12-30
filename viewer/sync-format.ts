import { z } from 'zod';
import { commitHeaderSchema, stateBlobSchema } from '../src/sync-snapshot';
import type { CommitHeader, StateBlob } from '../src/sync-snapshot';
import { withBookFormat } from '../src/project';
import type { PhotoIndex, Project } from '../src/project';

/*
 * The versions of the sync format this page reads (docs/decisions/0020-sync-format-3.md). Version 2 is the Electron
 * app's and stays in src/; version 3, which the native app writes for a book of format 8, is described here, so that
 * src/ stays as ImageFlow 1.1 has it.
 */

const headerOfVersion3 = z.object({
  ...commitHeaderSchema.shape,
  version: z.literal(3),
  // Counted in characters, not in UTF-16 units.
  title: z.string().refine((title) => [...title].length <= 400),
  bookFormat: z.literal(8),
}).strict();
/** What of a header this page needs to list a book, whichever version wrote it. */
const headerOfAnyVersion = z.looseObject({
  version: z.number(), commitId: z.string(), parents: z.array(z.string()), createdAt: z.iso.datetime(), title: z.string(),
  stateDigest: z.string(), coverDigest: z.string().optional(),
});
export type NewerHeader = z.infer<typeof headerOfAnyVersion> & { newer: true };
export type Header = CommitHeader | z.infer<typeof headerOfVersion3> | NewerHeader;

export const isNewer = (header: Header): header is NewerHeader => 'newer' in header;
export const newerReason = 'This book was saved by a newer ImageFlow than this page can read. Reload the page to get its latest version, or open the book in ImageFlow on your Mac.';

/**
 * A commit header as iCloud has it. One of a newer version is never skipped, since the book would then be shown as it
 * was before: it is listed and marked, or `newer` where not even that much of it is known. Undefined for a damaged one.
 */
export function readHeader(value: unknown): Header | 'newer' | undefined {
  const known = z.union([commitHeaderSchema, headerOfVersion3]).safeParse(value);
  if (known.success) return known.data;
  if (!value || typeof value !== 'object') return undefined;
  const { version, bookFormat } = value as { version?: unknown; bookFormat?: unknown };
  // The fields of a known version and more are a newer version's too.
  const more = commitHeaderSchema.loose().safeParse(value).success || headerOfVersion3.loose().safeParse(value).success;
  if (!more && !(typeof version === 'number' && version > 3) && !(version === 3 && typeof bookFormat === 'number' && bookFormat > 8)) return undefined;
  const listed = headerOfAnyVersion.safeParse(value);
  return listed.success ? { ...listed.data, newer: true } : 'newer';
}

const blobOfVersion2 = stateBlobSchema.extend({ version: z.literal(2), named: stateBlobSchema.shape.named.unwrap(), mirror: stateBlobSchema.shape.mirror.unwrap() }).strict();
export type State = StateBlob | z.infer<typeof blobOfVersion2>;
/** A state blob, or undefined for one of a version this page does not know. One that does not fit its schema is read anyway. */
export function readState(value: unknown, log: (text: string) => void): State | undefined {
  const parsed = z.union([stateBlobSchema, blobOfVersion2]).safeParse(value);
  if (parsed.success) return parsed.data;
  const { version, project } = (value ?? {}) as { version?: unknown; project?: { schemaVersion?: unknown } };
  if (typeof version === 'number' && version > 2 || Number(project?.schemaVersion) > 8) return undefined;
  log('state blob does not match its schema; reading it anyway');
  return value as State;
}

/** A linked source of format 8, `{ linked: { name } }`, as the renderer has them: its name for a path, and `linked: true`. */
const reference = (value: unknown) => {
  const linked = value && typeof value === 'object' ? (value as { linked?: unknown }).linked : undefined;
  return linked && typeof linked === 'object' ? { ...value as object, path: String((linked as { name?: unknown }).name ?? ''), linked: true } : value;
};
const references = (values: unknown) => Object.fromEntries(Object.entries(values ?? {}).map(([id, value]) => [id, reference(value)]));

/** The book of a state blob for the renderer in src/, which reads formats 1 to 7. Of format 8 only the linked sources differ. */
export function bookOf(state: State): { project: Project; photoIndex: PhotoIndex } {
  if (state.version === 1) {
    const photoIndex = state.photos as PhotoIndex;
    return { project: withBookFormat(state.project as Project, photoIndex), photoIndex };
  }
  const { texts, files, ...project } = state.project;
  return { project: { ...project, texts: references(texts), files: references(files) } as unknown as Project, photoIndex: references(state.photos) as unknown as PhotoIndex };
}
