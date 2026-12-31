import { z } from 'zod';
import { assetsMetaSchema } from './asset-facts';
import { mirrorEntrySchema, mirrorKey } from './mirror';

/**
 * Immutable sync snapshots (ADR 0010, Milestone 1). A sync remote keeps two kinds of immutable record per book, all
 * under the book's own prefix (ADR 0012, section 4):
 *
 * - a **commit header** (`books/<bookId>/snapshots/<commitId>.json`): a few hundred bytes naming its parents, the
 *   portable book-state revision and the digest of its state blob, so deriving the tips never parses whole books;
 * - a **state blob** (`books/<bookId>/content/<stateDigest>`): the full small book state, with machine-local linked
 *   paths reduced to their file names, the derived `assets-meta.json`, and digest maps of the content, owned originals
 *   and screen proxies it refers to, which are blobs of their own under the same prefix.
 *
 * Beside them a remote holds its identity (`remote.json`) and, for a book deleted from sync, a tombstone
 * (`books/<bookId>/deleted.json`).
 *
 * Pure and host-agnostic: no Node, Electron or filesystem APIs, so a web companion reads the same records.
 */
const sha256 = z.string().regex(/^[a-f0-9]{64}$/);
const uuid = z.uuid();
// `.jpg`, `.png`, `.webp`…: lower case, with the dot, as `extname` gives it.
const extension = z.string().regex(/^\.[a-z0-9]{1,10}$/);

// Version 2 came with the per-book layout (ADR 0012): a build that reads version 1 refuses it
// instead of looking for the book's blobs where they no longer are.
export const commitHeaderVersion = 2;
export const commitHeaderSchema = z.object({
  version: z.literal(commitHeaderVersion),
  commitId: uuid,
  bookId: uuid,
  // `[]` for the first commit, `[previous]` for an ordinary push, every superseded tip when a fork is closed.
  parents: z.array(uuid).max(16),
  bookStateRevision: sha256,
  createdAt: z.iso.datetime(),
  title: z.string().max(400),
  stateDigest: sha256,
  // The book's 320 px JPEG cover, `books/<bookId>/covers/<coverDigest>.jpg`, so a book that is only on the remote has a
  // thumbnail in the library (#283). A push without a cover of its own carries its parent's forward.
  coverDigest: sha256.optional(),
}).strict();
export type CommitHeader = z.infer<typeof commitHeaderSchema>;

// Paths of the content map: the book's own texts and files that project.json references, and every template file.
const contentPath = z.string().max(1024).refine((path) => /^(?:texts|files|template)\/./.test(path) &&
  path.split('/').every((part) => part && part !== '.' && part !== '..' && !part.includes('\\')), 'A content path must stay inside texts/, files/ or template/.');

export const stateBlobSchema = z.object({
  version: z.literal(1),
  // project.json and photos.json with every linked path reduced to its file name.
  project: z.record(z.string(), z.unknown()),
  photos: z.record(z.string(), z.unknown()),
  assetsMeta: assetsMetaSchema,
  // SHA-256 of each owned referenced text and file and of every template file, by its path in the book.
  content: z.record(contentPath, sha256),
  // Owned originals (photos/ entries that are not linked), by source ID: `books/<bookId>/originals/<digest><ext>`.
  originals: z.record(z.string(), z.object({ digest: sha256, ext: extension }).strict()),
  // When a commit first named each owned original's version and from which Mac (#283), carried forward while the version
  // stays: a commit names its originals before they upload (ADR 0012), so one that never arrives can be reported as never
  // uploaded from that Mac. A field of its own, so a build that does not know it reads the blob as one a newer version
  // wrote rather than as damaged.
  named: z.record(z.string(), z.object({ digest: sha256, at: z.iso.datetime(), by: z.string().max(100).optional() }).strict()).optional(),
  // Screen proxies by the original's digest: `books/<bookId>/proxies/<originalDigest>-preview-v1<ext>`, with the proxy's own SHA-256.
  proxies: z.record(sha256, z.object({ sha256, ext: z.enum(['.jpg', '.png']) }).strict()),
  // The mirror of the book's linked texts and parameter files (ADR 0015): the `sources` of `mirror.json`, by source
  // key, whose bytes are content blobs (`books/<bookId>/content/<digest>`). Written only for a book that has any, so
  // other books stay readable by a build from before it; such a build refuses a snapshot with it
  // instead of dropping the mirror. Not part of the book-state revision: a mirror alone never makes a book diverge.
  mirror: z.record(z.string().regex(mirrorKey), mirrorEntrySchema).optional(),
}).strict();
export type StateBlob = z.infer<typeof stateBlobSchema>;

// The file name of a path and the unlocated placeholder live with the locators that use them.
export { fileNameOf, unlocatedPath, unlocatedRoot } from './source-locator';
