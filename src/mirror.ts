import { z } from 'zod';
import type { SourceKey } from './source-locations';

/**
 * The mirror of a book's linked texts and parameter files (ADR 0015, section 1): the bytes each one had when a Mac last
 * read its original, in `mirror/` of the package, so the book shows and prints them where the original is not.
 * `mirror.json` in the book root records each source's digest. Both are derived, as `assets-meta.json` is: written
 * outside the save journal, Undo and the book-state revision, and rebuilt from the originals. Pure module: no host APIs.
 */
export const mirrorFile = 'mirror.json';
export const mirrorFolder = 'mirror';
/** The `mirror.json` version this build reads and writes. A file with another one is never written over. */
export const mirrorVersion = 1;

// Entries and the file keep keys this version does not know, as assets-meta.json does: a later provider records more
// with a mirror without a new format. Loose at run time, typed as stripping.
const object = <S extends z.ZodRawShape>(shape: S) => z.looseObject(shape) as unknown as z.ZodObject<S, z.core.$strip>;
export const mirrorEntrySchema = object({
  /** SHA-256 of the mirrored bytes, as hex. A mirror file with other bytes counts as absent. */
  digest: z.string().regex(/^[a-f0-9]{64}$/),
  /** The mirror file's extension: `.md` for a text, the original's for a parameter file, or none. */
  ext: z.string().regex(/^(\.[a-z0-9]{1,10})?$/),
  /** When a Mac read these bytes from the original, as an ISO instant. */
  observed: z.iso.datetime(),
});
export type MirrorEntry = z.infer<typeof mirrorEntrySchema>;
export const mirrorSchema = object({ version: z.literal(mirrorVersion), sources: z.record(z.string(), mirrorEntrySchema) });

// A source ID becomes a file name, so only one that is a plain name is mirrored.
const plainId = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
/** The extension a source's mirror file has: a text's is always Markdown. Undefined for an extension that is no plain one. */
export function mirrorExtension(kind: 'markdown' | 'file', path: string): string | undefined {
  if (kind === 'markdown') return '.md';
  const name = path.slice(path.lastIndexOf('/') + 1);
  const ext = name.lastIndexOf('.') > 0 ? name.slice(name.lastIndexOf('.')).toLowerCase() : '';
  return /^(\.[a-z0-9]{1,10})?$/.test(ext) ? ext : undefined;
}
/**
 * Where a source's mirror file is, relative to the book: `mirror/texts/<id>.md` or `mirror/files/<id><ext>`, one file
 * per source and named by its ID, so the package can be read by hand. Undefined for a key that names no text or file,
 * or an ID that is no plain file name.
 */
export function mirrorPath(key: SourceKey | string, ext: string): string | undefined {
  const at = key.indexOf(':');
  const kind = key.slice(0, at), id = key.slice(at + 1);
  if ((kind !== 'markdown' && kind !== 'file') || !plainId.test(id) || id.endsWith('.') || !/^(\.[a-z0-9]{1,10})?$/.test(ext)) return undefined;
  return mirrorFolder + '/' + (kind === 'markdown' ? 'texts' : 'files') + '/' + id + ext;
}

const dayOf = (iso: string) => new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' });
/** The day a copy was read from its original, as a sentence names it: "2 December 2026". Empty for no valid time. */
export const mirrorDay = (iso: string | undefined) => iso && !Number.isNaN(new Date(iso).getTime()) ? dayOf(iso) : '';
