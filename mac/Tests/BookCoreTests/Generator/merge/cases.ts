// What a family of merges is made with, and how its merges are run and written down. Each version is brought into the form
// sync gives the merge: `portableManifests` for this Mac's, a round trip through `canonicalJson` for the base and the other
// Mac's. The result is `mergeBookStates`'.
import { canonicalJson } from '../../../../../src/canonical-json';
import { conflictingTextPaths, formatMergeConflicts, mergeBookStates } from '../../../../../src/sync-merge';
import type { MergeBookInput, MergeConflictChoices, MergeSide } from '../../../../../src/sync-merge';
import { portableManifests } from '../../../../../src/sync-snapshot';
import { byLine, clone, LineBase, pretty, Random, repeatable, seedOf } from '../shared';
import type { Book, Fixture, Json } from '../shared';
import { mergeEdits, sha, Skip } from './edits';
import type { Edit, Edits, Version } from './edits';

export type MakeMerges = (cases: Merges) => void;
/** `manifest` changes the manifests of all three versions into what no build writes. */
type Merge = { name: string; prepare: Edit[]; a: Edit[]; b: Edit[]; manifest?: (project: Json) => void };

/** The merges of one family, which is one file. It has a random sequence of its own, so what is added to one leaves the others as they are. */
export class Merges {
  readonly all: Merge[] = [];
  readonly random: Random;
  private readonly counts = new Map<string, number>();
  /** `mixed`: how many merges of several edits to make. */
  constructor(readonly book: Book, readonly edits: Edits, family: string, readonly mixed: number) { this.random = new Random(seedOf(family)); }
  /** Two versions, `a` and `b`, of the book as `prepare` leaves it. */
  add = (label: string, a: Edit[], b: Edit[], prepare: Edit[] = [], manifest?: Merge['manifest']) => {
    const number = (this.counts.get(label) ?? 0) + 1;
    this.counts.set(label, number);
    this.all.push({ name: label + ' ' + number, a, b, prepare, manifest });
  };
}

function manifests(v: Version, stored: boolean) {
  const { project, photos } = portableManifests(v.files.project, v.files.photoIndex);
  const content: Record<string, string> = { ...v.template };
  for (const ref of Object.values(v.files.project.texts)) { const path = typeof ref === 'string' ? ref : (ref as Json).linked ? undefined : ref.path; if (path) content[path] = sha(v.texts[path] ?? 'missing:' + path); }
  for (const ref of Object.values(v.files.project.files)) if (typeof ref === 'string') content[ref] = sha(v.blobs[ref] ?? 'blob:' + ref);
  return JSON.parse(stored ? canonicalJson({ project, photos, content }) : JSON.stringify({ project, photos, content })) as { project: Json; photos: Json; content: Record<string, string> };
}

/** The book all families start from, and a file for each. */
export function mergeFixtures(book: Book, mixed: number, families: Record<string, MakeMerges>): Fixture[] {
  const edits = mergeEdits(book), { origin, run } = edits;
  const baseSchema = manifests(origin, false), baseStored = manifests(origin, true);
  const bases = { projectLocal: new LineBase(pretty(baseSchema.project)), photosLocal: new LineBase(pretty(baseSchema.photos)), projectStored: new LineBase(pretty(baseStored.project)), photosStored: new LineBase(pretty(baseStored.photos)) };
  // What a merge of three equal versions writes: the results are stored as changes of it.
  const unchanged = mergeBookStates({ base: clone(baseStored), local: clone(baseSchema), remote: clone(baseStored) }) as Json;
  const mergedBases = { projectMerged: new LineBase(pretty(unchanged.project)), photosMerged: new LineBase(pretty(unchanged.photos)) };
  const files = Object.entries(families).map(([family, make]) => {
    const cases = new Merges(book, edits, family, mixed), counts: Record<string, number> = {}, count = (what: string) => { counts[what] = (counts[what] ?? 0) + 1; };
    make(cases);
    const recorded = cases.all.flatMap(({ name, prepare, a, b, manifest }): Json[] => {
      const bytes = new Random(1);
      repeatable(() => bytes.int(256));
      let versions: [Version, Version, Version];
      try { const base = run(origin, prepare); versions = [base, run(base, a), run(base, b)]; } catch (error) {
        // The book has nothing this can be tried on.
        if (error instanceof Skip || /^(project|photos)\.json/.test((error as Error).message)) { count('skipped'); console.error('skipped', family, name, (error as Error).message); return []; }
        throw error;
      }
      return [false, true].map((swapped) => {
      const [base, ours, theirs] = [versions[0], versions[swapped ? 2 : 1], versions[swapped ? 1 : 2]];
      const input = { base: manifests(base, true), local: manifests(ours, false), remote: manifests(theirs, true) };
      if (manifest) for (const version of [input.base, input.local, input.remote]) manifest(version.project);
      const paths = conflictingTextPaths(input.base.content, input.local.content, input.remote.content), texts: Json = {};
      if (!versions.some((v) => (v as Json).noTexts)) for (const path of paths) texts[path] = { ...(base.texts[path] !== undefined ? { base: base.texts[path] } : {}), local: ours.texts[path] ?? '', remote: theirs.texts[path] ?? '' };
      const runs: Json[] = [];
      const merge = (choices?: MergeConflictChoices) => {
        count('merges');
        let result: Json;
        try { result = mergeBookStates({ ...clone(input), texts, prefer: 'remote', ...(choices ? { choices } : {}) } as MergeBookInput); } catch (error) { result = { throws: (error as Error).name }; }
        if (result.ok) for (const { kind } of result.conflicts) count(kind); else count('refused');
        runs.push({ ...(choices ? { choices } : {}), ...(result.ok ? { ok: true, project: mergedBases.projectMerged.delta(pretty(result.project)), photos: mergedBases.photosMerged.delta(pretty(result.photos)),
          content: Object.entries<Json>(result.content).filter(([path, c]) => !(c.source === 'local' && c.digest === input.local.content[path] && c.digest === input.base.content[path])).map(([path, c]) => [path, c.source, c.text ?? c.digest]), contentOrder: sha(Object.keys(result.content).join('\n')).slice(0, 12),
          conflicts: result.conflicts.map((c: Json) => [c.kind, c.path, c.winner, ...[c.id, c.location, c.label, c.localSummary, c.remoteSummary].map((s: Json) => s.toWellFormed())]), summary: (formatMergeConflicts(result.conflicts) as Json).toWellFormed() } : { ok: false, ...(result.throws ? { throws: result.throws } : { reason: result.reason }) }) });
        return result;
      };
      const first = merge();
      if (first.ok && first.conflicts.length) {
        const list = first.conflicts as { id: string; winner: MergeSide }[], flip = (side: MergeSide): MergeSide => side === 'local' ? 'remote' : 'local';
        merge({ defaultSide: 'local' });
        merge({ defaultSide: 'remote', byId: Object.fromEntries(list.map((c) => [c.id, flip(c.winner)])) });
        if (list.length > 1) merge({ defaultSide: 'remote', byId: Object.fromEntries(list.map((c, i) => [c.id, i % 2 ? 'local' : 'remote'])) });
      }
      const stored = (m: typeof input.base, local: boolean) => ({ project: (local ? bases.projectLocal : bases.projectStored).delta(pretty(m.project)), photos: (local ? bases.photosLocal : bases.photosStored).delta(pretty(m.photos)), content: m.content });
      const same = (m: typeof input.base) => { const s: Json = stored(m, m === input.local); s.content = Object.fromEntries([...new Set([...Object.keys(baseStored.content), ...Object.keys(m.content)])].filter((path) => m.content[path] !== baseStored.content[path]).map((path) => [path, m.content[path] ?? null])); if (!Object.keys(s.content).length) delete s.content; for (const k of ['project', 'photos']) if (s[k] === null) delete s[k]; return s; };
        return { name: family + '/' + name, order: swapped ? 'swapped' : 'given', base: same(input.base), local: same(input.local), remote: same(input.remote), ...(paths.length ? { conflictingTexts: paths, texts } : {}), runs };
      });
    });
    return { name: family, text: byLine({ cases: recorded }, ['cases']), report: { cases: recorded.length, ...counts } };
  });
  const texts = Object.fromEntries(Object.entries({ ...bases, ...mergedBases }).map(([key, base]) => [key, base.text]));
  return [{ name: 'book', text: byLine({ book: book.name, ...texts, content: baseStored.content }, []), report: {} }, ...files];
}
