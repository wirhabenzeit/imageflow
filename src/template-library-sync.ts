import { z } from 'zod';
import { canonicalJson } from './canonical-json';

/**
 * Account-level sync of the imported template library. Built-in templates ship with the app and have no records here;
 * a book's own template copy continues to sync in that book's snapshots, independently of this library.
 *
 * The object store never replaces an object, so a library change is an immutable operation and the template itself is
 * an immutable, content-addressed `.imageflow-template` archive. The store's modification time orders operations;
 * the operation ID breaks ties. A removal is an operation too, and stays after the entry is gone.
 */
export const templateLibrarySyncVersion = 1;
export const templateLibrarySyncPrefix = 'templates/';
export const templateLibraryOperationsPrefix = templateLibrarySyncPrefix + 'operations/';
export const templateLibraryArchivePrefix = templateLibrarySyncPrefix + 'archives/';

const sha256 = z.string().regex(/^[a-f0-9]{64}$/);
const uuid = z.uuid();
export const templateLibraryIdSchema = z.string().regex(/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/);

export const templateLibraryArchiveKey = (archive: string) => templateLibraryArchivePrefix + sha256.parse(archive);
export const templateLibraryOperationKey = (templateId: string, operationId: string, revision: number) =>
  templateLibraryOperationsPrefix + templateLibraryIdSchema.parse(templateId) + '/' + z.number().int().positive().parse(revision) + '-' + uuid.parse(operationId) + '.json';

export const templateLibraryOperationSchema = z.object({
  version: z.literal(templateLibrarySyncVersion),
  operationId: uuid,
  templateId: templateLibraryIdSchema,
  /** One more than the remote revision this change was based on; concurrent changes have the same revision. */
  revision: z.number().int().positive(),
  state: z.union([
    z.object({ hash: sha256, archive: sha256 }).strict(),
    z.object({ deleted: z.literal(true) }).strict(),
  ]),
}).strict();
export type TemplateLibraryOperation = z.infer<typeof templateLibraryOperationSchema>;
/** Structural on purpose: this pure module does not depend on the desktop store. */
export type TemplateLibraryOperationEntry = { key: string; size: number; lastModified: Date; operation: TemplateLibraryOperation };

/** A sync record from a later format is not this version's to replace or ignore. */
export class NewerTemplateLibrarySyncFormatError extends Error {
  readonly code = 'TEMPLATE_SYNC_FORMAT_NEWER';
  constructor() {
    super('The template library was synced by a newer version of ImageFlow. Update ImageFlow to sync it. The library on this Mac was not changed.');
    this.name = 'NewerTemplateLibrarySyncFormatError';
  }
}

/** An operation as stored, or undefined for an unrelated or incomplete object under the operations prefix. */
export function readTemplateLibraryOperation(value: unknown): TemplateLibraryOperation | undefined {
  const parsed = templateLibraryOperationSchema.safeParse(value);
  if (parsed.success) return parsed.data;
  if (value && typeof value === 'object') {
    const version = (value as { version?: unknown }).version;
    if (typeof version === 'number' && version > templateLibrarySyncVersion) throw new NewerTemplateLibrarySyncFormatError();
    // A complete current-version record with fields this version does not know is newer too, not a damaged record to
    // skip while this Mac uploads an older state over it.
    if (version === templateLibrarySyncVersion && templateLibraryOperationSchema.loose().safeParse(value).success) {
      throw new NewerTemplateLibrarySyncFormatError();
    }
  }
  return undefined;
}

export const encodeTemplateLibraryOperation = (operation: TemplateLibraryOperation) =>
  new TextEncoder().encode(canonicalJson(templateLibraryOperationSchema.parse(operation)) + '\n');

/**
 * The latest operation for each template: causally later revisions first, then the store's time and immutable ID for
 * concurrent ones. Revision comes before time because stores may assign the same timestamp to a change and its successor.
 */
export function currentTemplateLibraryOperations(entries: readonly TemplateLibraryOperationEntry[]) {
  const current = new Map<string, TemplateLibraryOperationEntry>();
  for (const entry of entries) {
    const previous = current.get(entry.operation.templateId);
    if (!previous || previous.operation.revision < entry.operation.revision ||
      (previous.operation.revision === entry.operation.revision && (previous.lastModified.getTime() < entry.lastModified.getTime() ||
      (previous.lastModified.getTime() === entry.lastModified.getTime() && previous.operation.operationId < entry.operation.operationId)))) {
      current.set(entry.operation.templateId, entry);
    }
  }
  return current;
}
