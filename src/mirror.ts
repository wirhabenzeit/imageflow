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

/**
 * How the mirror of one source resolves between this Mac and a snapshot (ADR 0015, Who updates it). Per source, and
 * never a divergence of the book:
 * - the same bytes on both sides: nothing to do;
 * - only one side has a mirror: that one;
 * - other bytes: the reading made later (`observed`), and the snapshot's on a tie.
 *
 * A Mac reads a changed original at a later time than any snapshot made before the change, so its reading goes up. A
 * Mac that only ever took its mirror from a snapshot has that snapshot's time and never pushes it back. Two Macs whose
 * originals differ each keep their own reading (a Mac that reads its original never takes the snapshot's, see
 * `adoptMirror`), and the snapshot holds the one read last, without the two pushing in turn.
 */
export function mirrorWinner(local: MirrorEntry | undefined, remote: MirrorEntry | undefined): 'local' | 'remote' | undefined {
  if (!local || !remote) return local ? 'local' : remote ? 'remote' : undefined;
  if (local.digest === remote.digest) return undefined;
  return Date.parse(local.observed) > Date.parse(remote.observed) ? 'local' : 'remote';
}
/** The key of a mirrored source: a text or a file, by its ID. */
export const mirrorKey = /^(?:markdown|file):[A-Za-z0-9](?:[A-Za-z0-9._-]{0,126}[A-Za-z0-9_-])?$/;
/**
 * Whether this Mac's mirror has a reading the snapshot lacks or that is later than the snapshot's: a reason to push.
 * `keys` are the linked texts and files of the book the snapshot is compared as, where that is not the book the mirror
 * was read for (one just pulled or merged): a source it no longer links has nothing to push.
 */
export const mirrorAhead = (local: Readonly<Record<string, MirrorEntry>>, remote: Readonly<Record<string, MirrorEntry>> | undefined, keys?: Iterable<string>) => {
  const linked = keys && new Set(keys);
  return Object.entries(local).some(([key, entry]) => (!linked || linked.has(key)) && mirrorWinner(entry, remote?.[key]) === 'local');
};
/**
 * The mirror map a snapshot carries: for each of the book's linked texts and files (`keys`), this Mac's reading where
 * it wins, else what the snapshot before had (`base`). Undefined for a book without any, so its snapshot stays
 * readable by a build from before the mirror.
 */
export function snapshotMirror(keys: Iterable<string>, local: Readonly<Record<string, MirrorEntry>>, base: Readonly<Record<string, MirrorEntry>> | undefined): Record<string, MirrorEntry> | undefined {
  const entries = Object.fromEntries([...keys].flatMap((key): [string, MirrorEntry][] => {
    const entry = mirrorWinner(local[key], base?.[key]) === 'local' ? local[key] : base?.[key] ?? local[key];
    return entry ? [[key, entry]] : [];
  }));
  return Object.keys(entries).length ? entries : undefined;
}
