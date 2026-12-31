import { z } from 'zod';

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

const dayOf = (iso: string) => new Date(iso).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' });
/** The day a copy was read from its original, as a sentence names it: "2 December 2026". Empty for no valid time. */
export const mirrorDay = (iso: string | undefined) => iso && !Number.isNaN(new Date(iso).getTime()) ? dayOf(iso) : '';

/** The key of a mirrored source: a text or a file, by its ID. */
export const mirrorKey = /^(?:markdown|file):[A-Za-z0-9](?:[A-Za-z0-9._-]{0,126}[A-Za-z0-9_-])?$/;
