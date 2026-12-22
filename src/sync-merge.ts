import { isAlias, isCollection, isScalar, Pair, parseDocument, stringify, visit, YAMLMap } from 'yaml';
import type { Document } from 'yaml';
import { parameterValues } from './asset-usage';
import { canonicalJson } from './canonical-json';
import { photoIndexSchema, projectSchema, storedBoxes, withBookFormat } from './project';
import { removeSetItem } from './photo-sets';
import type { BoxState, PhotoIndex, Project, SpreadState } from './project';
import { sourceLinked, sourcePath, textDialectId } from './source-locations';
import type { SourceReference } from './source-locations';
import { locatorKindOf, portableEntry, readLocator } from './source-locator';
import type { CommitHeader } from './sync-snapshot';

/**
 * Domain-aware 3-way merge for ImageFlow sync (ADR 0010, Milestone 2).
 *
 * Pure and host-agnostic: no Node, Electron or filesystem APIs. Compares `(base, local, remote)` layer by layer:
 * 1. Whole content files (`template/*`, `texts/*`, `files/*`): one side changed takes that side; owned Markdown files
 *    edited on both sides merge YAML frontmatter by key and body lines via diff3; conflicting template or data files
 *    never auto-merge.
 * 2. `project.json` & `photos.json` by stable identity: spreads (with 3-way order merge), pages, boxes, elements,
 *    parameters (including list parameters by item `id`), displaced items, cover, book-wide fields, texts, files and
 *    photos (separating portable locators from metadata fields so relinking or Copy into Book merges cleanly with
 *    caption/title edits). Unknown keys are preserved on every object (ADR 0010, guardrail 2).
 * 3. Cross-file referential integrity: a photo, text or file deleted on one Mac while placed or referenced on the
 *    other is retained and flagged as a conflict rather than leaving a dangling reference.
 *
 * For any real collision (both sides changed the same value differently), the merger picks a provisional winner
 * (`prefer`, defaulting to `'remote'` so the local pre-merge conflict copy holds every displaced local value) and
 * records a structured `MergeConflict`.
 */

export type MergeSide = 'local' | 'remote';

export const mergeConflictKinds = [
  'book-field',
  'book-param',
  'cover',
  'spread-order',
  'spread-delete-edit',
  'spread-field',
  'spread-param',
  'box',
  'box-param',
  'element-param',
  'photo',
  'text-ref',
  'file-ref',
  'text-content',
  'file-content',
  'template-file',
] as const;
export type MergeConflictKind = typeof mergeConflictKinds[number];

export type MergeConflict = {
  /** Stable identifier matching a user's resolution choice back to this exact conflict. */
  id: string;
  kind: MergeConflictKind;
  /** Human-readable place where the conflict lives (e.g. `Spread “overview” → map → zoom`). */
  location: string;
  /** Short human-readable location and summary of the collision. */
  label: string;
  /** Concise description of this Mac's value or change, for side-by-side resolution UI. */
  localSummary: string;
  /** Concise description of the other Mac's value or change, for side-by-side resolution UI. */
  remoteSummary: string;
  /** Structured path segments for programmatic inspection and tests. */
  path: string[];
  /** Which side was kept in the merged result. */
  winner: MergeSide;
};

/** Whether a conflict is a whole-file or overlapping text collision where a backup copy is suggested by default. */
export const isFileConflict = (conflict: Pick<MergeConflict, 'kind'>) =>
  conflict.kind === 'template-file' || conflict.kind === 'file-content' || conflict.kind === 'text-content';

export type MergeConflictChoices = {
  /** Default side for any conflict not listed in `byId`. Defaults to `'remote'`. */
  defaultSide?: MergeSide;
  /** Explicit per-conflict resolution keyed by `MergeConflict.id`. */
  byId?: Readonly<Record<string, MergeSide>>;
};

export type MergeManifestInput = {
  project: Record<string, unknown>;
  photos: Record<string, unknown>;
  content: Record<string, string>;
};

export type MergeBookInput = {
  base: MergeManifestInput;
  local: MergeManifestInput;
  remote: MergeManifestInput;
  /** UTF-8 text of owned `texts/*` paths that both sides modified differently, for frontmatter + line diff3. */
  texts?: Record<string, { base?: string; local: string; remote: string }>;
  /** Provisional winner when both sides change the same value differently. Defaults to `'remote'`. */
  prefer?: MergeSide;
  /** Explicit per-conflict choices (e.g. from the conflict resolution UI); overrides `prefer`. */
  choices?: MergeConflictChoices;
};

export type MergedContentEntry =
  | { source: 'local'; digest: string }
  | { source: 'remote'; digest: string }
  | { source: 'base'; digest: string }
  | { source: 'merged'; text: string };

export type MergeBookResult =
  | {
      ok: true;
      project: Project;
      photos: PhotoIndex;
      content: Record<string, MergedContentEntry>;
      conflicts: MergeConflict[];
    }
  | { ok: false; reason: string };

const has = (record: Record<string, unknown> | undefined, key: string): boolean => !!record && Object.hasOwn(record, key);
const isPlainObject = (value: unknown): value is Record<string, unknown> => {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const proto = Object.getPrototypeOf(value);
  return proto === Object.prototype || proto === null;
};
const same = (a: unknown, b: unknown): boolean => (a === undefined || b === undefined ? a === b : canonicalJson(a) === canonicalJson(b));
const unionKeys = (...records: (Record<string, unknown> | undefined)[]) => {
  const keys = new Set<string>();
  for (const record of records) if (record) for (const key of Object.keys(record)) keys.add(key);
  return [...keys];
};

function shortValue(value: unknown): string | undefined {
  if (typeof value === 'number' || typeof value === 'boolean') return String(value);
  if (typeof value === 'string') {
    const clean = value.replace(/\s+/g, ' ').trim();
    const clipped = clean.length > 36 ? clean.slice(0, 35) + '…' : clean;
    return '“' + clipped + '”';
  }
  if (value === undefined) return 'None';
  return undefined;
}

function summarizeValue(value: unknown, fallback: string): string {
  const scalar = shortValue(value);
  if (scalar !== undefined) return scalar;
  if (isPlainObject(value) && typeof value.zoom === 'number' && typeof value.centerX === 'number' && typeof value.centerY === 'number') {
    return `Zoom ${Number(value.zoom.toFixed(2))}× (${Math.round(value.centerX * 100)}%, ${Math.round(value.centerY * 100)}%)`;
  }
  if (isPlainObject(value) && typeof value.centerX === 'number' && typeof value.centerY === 'number') {
    return `Focus (${Math.round(value.centerX * 100)}%, ${Math.round(value.centerY * 100)}%)`;
  }
  return fallback;
}

function summarizeAssignment(assign: string): string {
  if (assign.startsWith('photo:')) return `Photo “${assign.slice('photo:'.length)}”`;
  if (assign.startsWith('text:')) return `Text “${assign.slice('text:'.length)}”`;
  return 'Empty';
}

function conflictDetail(label: string, local: unknown, remote: unknown, winner: MergeSide): string {
  const l = shortValue(local);
  const r = shortValue(remote);
  if (l === undefined || r === undefined) return label;
  const kept = winner === 'local' ? l : r;
  const other = winner === 'local' ? r : l;
  return winner === 'remote' ? `${label} (kept ${kept}; this Mac had ${other})` : `${label} (kept ${kept}; other Mac had ${other})`;
}

/** The path that names a source, or `fallback` for one without a path to show (linked, or a photo of another app). */
const summarizeSource = (path: unknown, fallback: string) => path === undefined ? fallback : summarizeValue(path, fallback);

const conflictId = (kind: MergeConflictKind, path: readonly string[]) => kind + ':' + path.join('/');

/** Whether `ancestorId` is an ancestor of `descendantId` (or equal to it) in `commits`. */
export function isAncestor(commits: readonly Pick<CommitHeader, 'commitId' | 'parents'>[], ancestorId: string, descendantId: string): boolean {
  if (ancestorId === descendantId) return true;
  const byId = new Map(commits.map((commit) => [commit.commitId, commit]));
  const visited = new Set<string>();
  const queue = [descendantId];
  while (queue.length) {
    const id = queue.shift()!;
    if (visited.has(id)) continue;
    visited.add(id);
    const commit = byId.get(id);
    if (!commit) continue;
    for (const parent of commit.parents) {
      if (parent === ancestorId) return true;
      if (!visited.has(parent)) queue.push(parent);
    }
  }
  return false;
}

/**
 * Nearest common ancestor of two commits in `commits`, or undefined when their histories do not meet.
 * Drops any shared ancestor that is itself an ancestor of another shared ancestor (true LCA / maximal common
 * ancestors), then breaks ties by furthest distance, total distance, and latest `createdAt`.
 */
export function findCommonAncestor<T extends Pick<CommitHeader, 'commitId' | 'parents' | 'createdAt'>>(
  commits: readonly T[],
  aId: string,
  bId: string,
): T | undefined {
  const byId = new Map(commits.map((commit) => [commit.commitId, commit]));
  if (!byId.has(aId) || !byId.has(bId)) return undefined;
  const distances = (start: string) => {
    const dist = new Map<string, number>([[start, 0]]);
    const queue = [start];
    for (let i = 0; i < queue.length; i++) {
      const id = queue[i];
      const depth = dist.get(id)!;
      const commit = byId.get(id);
      if (!commit) continue;
      for (const parent of commit.parents) {
        if (byId.has(parent) && !dist.has(parent)) {
          dist.set(parent, depth + 1);
          queue.push(parent);
        }
      }
    }
    return dist;
  };
  const distA = distances(aId);
  const distB = distances(bId);
  const common: string[] = [];
  for (const id of distA.keys()) if (distB.has(id)) common.push(id);
  if (!common.length) return undefined;

  // Exclude any shared ancestor that is strictly behind another shared ancestor.
  const superseded = new Set<string>();
  for (const id of common) {
    if (superseded.has(id)) continue;
    const stack = [...(byId.get(id)?.parents ?? [])];
    const seen = new Set<string>();
    while (stack.length) {
      const parent = stack.pop()!;
      if (seen.has(parent) || !byId.has(parent)) continue;
      seen.add(parent);
      superseded.add(parent);
      for (const next of byId.get(parent)!.parents) if (!seen.has(next)) stack.push(next);
    }
  }

  let best: { commit: T; maxDist: number; sumDist: number } | undefined;
  for (const id of common) {
    if (superseded.has(id)) continue;
    const da = distA.get(id)!;
    const db = distB.get(id)!;
    const commit = byId.get(id)!;
    const maxDist = Math.max(da, db);
    const sumDist = da + db;
    if (!best ||
      maxDist < best.maxDist ||
      (maxDist === best.maxDist && sumDist < best.sumDist) ||
      (maxDist === best.maxDist && sumDist === best.sumDist &&
        (commit.createdAt.localeCompare(best.commit.createdAt) > 0 ||
          (commit.createdAt === best.commit.createdAt && commit.commitId.localeCompare(best.commit.commitId) > 0)))) {
      best = { commit, maxDist, sumDist };
    }
  }
  return best?.commit;
}

/** Concise human-readable summary of conflicts for notices, tooltips and save history labels. */
export function formatMergeConflicts(conflicts: readonly MergeConflict[], maxShown = 3): string {
  if (!conflicts.length) return '';
  const shown = conflicts.slice(0, maxShown).map(({ label }) => label);
  const rest = conflicts.length - shown.length;
  return rest > 0 ? shown.join('; ') + `; and ${rest} more` : shown.join('; ');
}

/**
 * Longest common subsequence of two string arrays, returning the matching index pairs `(i, j)` in ascending order.
 * Returns `undefined` if `a.length * b.length` exceeds `maxCells` so callers can fall back cleanly.
 */
function lcsPairs(a: readonly string[], b: readonly string[], maxCells = 2_000_000): [number, number][] | undefined {
  const n = a.length;
  const m = b.length;
  if (!n || !m) return [];
  if (n * m > maxCells) return undefined;
  const cols = m + 1;
  const dp = new Int32Array((n + 1) * cols);
  for (let i = n - 1; i >= 0; i--) {
    const row = i * cols;
    const next = (i + 1) * cols;
    for (let j = m - 1; j >= 0; j--) {
      dp[row + j] = a[i] === b[j] ? dp[next + j + 1] + 1 : Math.max(dp[next + j], dp[row + j + 1]);
    }
  }
  const pairs: [number, number][] = [];
  let i = 0, j = 0;
  while (i < n && j < m) {
    if (a[i] === b[j]) { pairs.push([i, j]); i++; j++; }
    else if (dp[(i + 1) * cols + j] >= dp[i * cols + j + 1]) i++;
    else j++;
  }
  return pairs;
}

/**
 * 3-way merge of an ordered sequence of unique IDs (`project.spreads`, list-parameter items).
 *
 * `kept` is the already-resolved set of surviving IDs (deleted items excluded, delete-vs-edit items retained, newly
 * added items included). Disjoint reorders and insertions merge cleanly; only moving the same ID to different anchors
 * on both sides flags a conflict.
 */
export function mergeIdSequence(
  baseIds: readonly string[],
  localIds: readonly string[],
  remoteIds: readonly string[],
  { kept, prefer = 'remote' }: { kept: ReadonlySet<string>; prefer?: MergeSide },
): { ids: string[]; conflicted: boolean; movedConflicts: string[] } {
  const localSet = new Set(localIds);
  const remoteSet = new Set(remoteIds);
  // Only IDs present in all three sequences are compared for reorders; newly added IDs and delete-vs-edit IDs kept
  // from one side are inserted relative to their anchor below.
  const common = baseIds.filter((id) => kept.has(id) && localSet.has(id) && remoteSet.has(id));
  const commonSet = new Set(common);
  const localCommon = localIds.filter((id) => commonSet.has(id));
  const remoteCommon = remoteIds.filter((id) => commonSet.has(id));
  const equal = (x: readonly string[], y: readonly string[]) => x.length === y.length && x.every((v, i) => v === y[i]);

  let mergedCommon: string[];
  const movedConflicts: string[] = [];
  if (equal(localCommon, remoteCommon)) {
    mergedCommon = [...localCommon];
  } else if (equal(localCommon, common)) {
    mergedCommon = [...remoteCommon];
  } else if (equal(remoteCommon, common)) {
    mergedCommon = [...localCommon];
  } else {
    const movedIn = (order: readonly string[]) => {
      const pairs = lcsPairs(common, order);
      if (!pairs) return new Set(order);
      const stayed = new Set(pairs.map(([i]) => common[i]));
      return new Set(order.filter((id) => !stayed.has(id)));
    };
    const localMoved = movedIn(localCommon);
    const remoteMoved = movedIn(remoteCommon);
    // Anchor of `id` in `order`: nearest preceding element that did not move on that side (or null for start).
    const anchorOf = (order: readonly string[], moved: ReadonlySet<string>, id: string): string | null => {
      const idx = order.indexOf(id);
      for (let i = idx - 1; i >= 0; i--) if (!moved.has(order[i])) return order[i];
      return null;
    };
    for (const id of common) {
      if (localMoved.has(id) && remoteMoved.has(id)) {
        if (anchorOf(localCommon, localMoved, id) !== anchorOf(remoteCommon, remoteMoved, id)) movedConflicts.push(id);
      }
    }
    const baseOrder = prefer === 'local' ? localCommon : remoteCommon;
    const baseMoved = prefer === 'local' ? localMoved : remoteMoved;
    const otherOrder = prefer === 'local' ? remoteCommon : localCommon;
    const otherMoved = prefer === 'local' ? remoteMoved : localMoved;
    mergedCommon = [...baseOrder];
    // Replay non-conflicting moves from the other side onto `mergedCommon`.
    const placedAfter = new Map<string | null, string>();
    for (const id of otherOrder) {
      if (!otherMoved.has(id) || baseMoved.has(id)) continue;
      const anchor = anchorOf(otherOrder, otherMoved, id);
      const currentIdx = mergedCommon.indexOf(id);
      if (currentIdx >= 0) mergedCommon.splice(currentIdx, 1);
      const prev = placedAfter.get(anchor);
      const targetAnchor = prev !== undefined ? prev : anchor;
      const insertAt = targetAnchor === null ? 0 : mergedCommon.indexOf(targetAnchor) + 1;
      mergedCommon.splice(Math.max(0, insertAt), 0, id);
      placedAfter.set(anchor, id);
    }
  }

  // Insert newly added IDs and delete-vs-edit restored IDs relative to their nearest preceding surviving ID on their side.
  const result = [...mergedCommon];
  const present = new Set(result);
  const insertedAfter = new Map<string | null, string>();
  const insertRemaining = (sideIds: readonly string[]) => {
    for (let idx = 0; idx < sideIds.length; idx++) {
      const id = sideIds[idx];
      if (!kept.has(id) || present.has(id)) continue;
      let anchor: string | null = null;
      for (let i = idx - 1; i >= 0; i--) {
        if (present.has(sideIds[i])) { anchor = sideIds[i]; break; }
      }
      // Keep preferred-side insertions ahead of other-side insertions at the same anchor.
      const prev = insertedAfter.get(anchor);
      const after = prev !== undefined && present.has(prev) ? prev : anchor;
      const at = after === null ? 0 : result.indexOf(after) + 1;
      result.splice(Math.max(0, at), 0, id);
      present.add(id);
      insertedAfter.set(anchor, id);
    }
  };
  if (prefer === 'local') { insertRemaining(localIds); insertRemaining(remoteIds); }
  else { insertRemaining(remoteIds); insertRemaining(localIds); }

  return { ids: result, conflicted: movedConflicts.length > 0, movedConflicts };
}

// --- Line-based diff3 & Markdown merge ---

type TextHunk = { baseStart: number; baseEnd: number; lines: string[] };

/** Splits text into lines keeping each line's own terminator (`\r\n`, `\n`, or none on the last line). */
function splitLines(text: string): string[] {
  if (!text) return [];
  const lines: string[] = [];
  let start = 0;
  for (let i = 0; i < text.length; i++) {
    if (text[i] === '\n') { lines.push(text.slice(start, i + 1)); start = i + 1; }
  }
  if (start < text.length) lines.push(text.slice(start));
  return lines;
}

function diffLines(base: readonly string[], target: readonly string[]): TextHunk[] {
  let prefix = 0;
  while (prefix < base.length && prefix < target.length && base[prefix] === target[prefix]) prefix++;
  let suffix = 0;
  while (suffix < base.length - prefix && suffix < target.length - prefix &&
    base[base.length - 1 - suffix] === target[target.length - 1 - suffix]) suffix++;
  const baseMid = base.slice(prefix, base.length - suffix);
  const targetMid = target.slice(prefix, target.length - suffix);
  if (!baseMid.length && !targetMid.length) return [];
  const pairs = lcsPairs(baseMid, targetMid);
  if (!pairs) return [{ baseStart: prefix, baseEnd: base.length - suffix, lines: targetMid }];
  const hunks: TextHunk[] = [];
  let bi = 0, ti = 0;
  for (const [mb, mt] of pairs) {
    if (mb > bi || mt > ti) hunks.push({ baseStart: prefix + bi, baseEnd: prefix + mb, lines: targetMid.slice(ti, mt) });
    bi = mb + 1;
    ti = mt + 1;
  }
  if (bi < baseMid.length || ti < targetMid.length) {
    hunks.push({ baseStart: prefix + bi, baseEnd: prefix + baseMid.length, lines: targetMid.slice(ti) });
  }
  return hunks;
}

function hunksOverlap(a: TextHunk, b: TextHunk): boolean {
  if (a.baseStart === a.baseEnd && b.baseStart === b.baseEnd) return a.baseStart === b.baseStart;
  if (a.baseStart === a.baseEnd) return a.baseStart >= b.baseStart && a.baseStart <= b.baseEnd;
  if (b.baseStart === b.baseEnd) return b.baseStart >= a.baseStart && b.baseStart <= a.baseEnd;
  return Math.max(a.baseStart, b.baseStart) < Math.min(a.baseEnd, b.baseEnd);
}

function applyHunksToSlice(base: readonly string[], start: number, end: number, hunks: readonly TextHunk[]): string[] {
  const out: string[] = [];
  let pos = start;
  for (const hunk of hunks) {
    if (hunk.baseStart > pos) out.push(...base.slice(pos, hunk.baseStart));
    out.push(...hunk.lines);
    pos = hunk.baseEnd;
  }
  if (pos < end) out.push(...base.slice(pos, end));
  return out;
}

/** Standard line-based diff3 merge: disjoint edits merge cleanly, colliding regions take `prefer` and flag `conflicted`. */
export function mergeTextLines(base: string, local: string, remote: string, prefer: MergeSide = 'remote'): { text: string; conflicted: boolean } {
  if (local === remote) return { text: local, conflicted: false };
  if (local === base) return { text: remote, conflicted: false };
  if (remote === base) return { text: local, conflicted: false };
  const baseLines = splitLines(base);
  const localHunks = diffLines(baseLines, splitLines(local));
  const remoteHunks = diffLines(baseLines, splitLines(remote));
  const out: string[] = [];
  let pos = 0, li = 0, ri = 0;
  let conflicted = false;
  while (li < localHunks.length || ri < remoteHunks.length) {
    const lh = localHunks[li];
    const rh = remoteHunks[ri];
    if (!rh || (lh && lh.baseEnd < rh.baseStart && !hunksOverlap(lh, rh)) || (lh && lh.baseEnd <= rh.baseStart && !hunksOverlap(lh, rh))) {
      if (lh.baseStart > pos) out.push(...baseLines.slice(pos, lh.baseStart));
      out.push(...lh.lines);
      pos = lh.baseEnd;
      li++;
      continue;
    }
    if (!lh || (rh.baseEnd <= lh.baseStart && !hunksOverlap(lh, rh))) {
      if (rh.baseStart > pos) out.push(...baseLines.slice(pos, rh.baseStart));
      out.push(...rh.lines);
      pos = rh.baseEnd;
      ri++;
      continue;
    }
    // Overlapping cluster: collect every local and remote hunk that touches the growing span.
    const clusterLocal: TextHunk[] = [lh];
    const clusterRemote: TextHunk[] = [rh];
    let clusterStart = Math.min(lh.baseStart, rh.baseStart);
    let clusterEnd = Math.max(lh.baseEnd, rh.baseEnd);
    li++;
    ri++;
    for (;;) {
      let grew = false;
      const span: TextHunk = { baseStart: clusterStart, baseEnd: clusterEnd, lines: [] };
      if (li < localHunks.length && hunksOverlap(span, localHunks[li])) {
        clusterLocal.push(localHunks[li]);
        clusterEnd = Math.max(clusterEnd, localHunks[li].baseEnd);
        li++;
        grew = true;
      }
      const span2: TextHunk = { baseStart: clusterStart, baseEnd: clusterEnd, lines: [] };
      if (ri < remoteHunks.length && hunksOverlap(span2, remoteHunks[ri])) {
        clusterRemote.push(remoteHunks[ri]);
        clusterEnd = Math.max(clusterEnd, remoteHunks[ri].baseEnd);
        ri++;
        grew = true;
      }
      if (!grew) break;
    }
    if (clusterStart > pos) out.push(...baseLines.slice(pos, clusterStart));
    const lSlice = applyHunksToSlice(baseLines, clusterStart, clusterEnd, clusterLocal);
    const rSlice = applyHunksToSlice(baseLines, clusterStart, clusterEnd, clusterRemote);
    if (lSlice.length === rSlice.length && lSlice.every((line, i) => line === rSlice[i])) {
      out.push(...lSlice);
    } else {
      conflicted = true;
      out.push(...(prefer === 'local' ? lSlice : rSlice));
    }
    pos = clusterEnd;
  }
  if (pos < baseLines.length) out.push(...baseLines.slice(pos));
  return { text: out.join(''), conflicted };
}

const FM_OPEN = /^\uFEFF?---[ \t]*$/;
const FM_CLOSE = /^(?:---|\.\.\.)[ \t]*$/;
const FM_LOOKS_LIKE_YAML = /^\s*(?:[A-Za-z0-9_"'][^:\n]*:(?:\s|$)|-\s)/;

type ParsedMarkdown = {
  /** Raw frontmatter block including its opening/closing fences and trailing newline, or undefined when none. */
  rawHeader?: string;
  /** Parsed YAML mapping when `rawHeader` is a valid mapping, `invalid` when malformed YAML, `undefined` when absent. */
  meta?: Record<string, unknown> | 'invalid';
  /** What `meta` calls the keys that are no plain values in the YAML (see `collectionKeys`). */
  collectionKeys?: readonly string[];
  body: string;
  newline: '\r\n' | '\n';
};

function parseMarkdownForMerge(source: string): ParsedMarkdown {
  const newline: '\r\n' | '\n' = source.includes('\r\n') ? '\r\n' : '\n';
  const lines = source.split('\n');
  if (!FM_OPEN.test(lines[0].replace(/\r$/, ''))) return { body: source, newline };
  const close = lines.findIndex((line, i) => i > 0 && FM_CLOSE.test(line.replace(/\r$/, '')));
  if (close < 0) return { body: source, newline };
  const yaml = lines.slice(1, close).map((line) => line.replace(/\r$/, '')).join('\n');
  const end = lines.slice(0, close + 1).join('\n').length + (close + 1 < lines.length ? 1 : 0);
  const rawHeader = source.slice(0, end);
  const body = source.slice(end);
  const intended = yaml.split('\n').find((line) => line.trim())?.match(FM_LOOKS_LIKE_YAML) != null || !yaml.trim();
  const document = parseDocument(yaml, { schema: 'core', version: '1.2', uniqueKeys: true });
  if (document.errors.length) return intended ? { rawHeader, meta: 'invalid', body, newline } : { body: source, newline };
  let value: unknown;
  try { value = document.toJS({ maxAliasCount: 50 }); } catch { return { rawHeader, meta: 'invalid', body, newline }; }
  if (value == null) return { rawHeader, meta: {}, body, newline };
  if (!isPlainObject(value)) return intended ? { rawHeader, meta: 'invalid', body, newline } : { body: source, newline };
  return { rawHeader, meta: value, collectionKeys: collectionKeys(document), body, newline };
}

/**
 * The names JavaScript gives the keys of a front matter that are collections (or tagged objects): `created: {{date}}` is
 * YAML for a mapping with the mapping `{date}` as its key, read as `{ created: { '{ date }': null } }`. Written back,
 * such a key would be a string.
 */
function collectionKeys(document: Document): string[] {
  const names: string[] = [];
  visit(document, { Pair(_, pair) {
    const key = isAlias(pair.key) ? pair.key.resolve(document) : pair.key;
    if (!isCollection(key) && !(isScalar(key) && key.value && typeof key.value === 'object')) return;
    const only = new YAMLMap();
    only.items.push(new Pair(pair.key, null));
    names.push(...Object.keys(only.toJS(document)));
  } });
  return names;
}

/** Whether a mapping anywhere in `value` has one of these keys. */
function hasKeyIn(value: unknown, names: readonly string[]): boolean {
  if (!value || typeof value !== 'object') return false;
  return (!Array.isArray(value) && names.some((name) => has(value as Record<string, unknown>, name))) ||
    Object.values(value).some((item) => hasKeyIn(item, names));
}

/**
 * Whether front matter holds only what a merge by key can compare and write back: no tagged values (`!!timestamp`,
 * `!!binary`, `!!set`), which YAML reads as other objects, and nothing that contains itself through an alias.
 */
function plainMeta(value: unknown, parents: readonly unknown[] = []): boolean {
  if (!value || typeof value !== 'object') return true;
  if (parents.includes(value) || !(Array.isArray(value) || isPlainObject(value))) return false;
  return Object.values(value).every((item) => plainMeta(item, [...parents, value]));
}

/** `same` for front matter, whose numbers may be `.inf` and `.nan`: canonical JSON refuses those. */
function sameMeta(a: unknown, b: unknown): boolean {
  if (Array.isArray(a) && Array.isArray(b)) return a.length === b.length && a.every((item, i) => sameMeta(item, b[i]));
  if (isPlainObject(a) && isPlainObject(b)) {
    return unionKeys(a, b).every((key) => sameMeta(has(a, key) ? a[key] : undefined, has(b, key) ? b[key] : undefined));
  }
  return a === b || (Number.isNaN(a) && Number.isNaN(b));
}

function mergePlainRecord(
  base: Record<string, unknown> | undefined,
  local: Record<string, unknown> | undefined,
  remote: Record<string, unknown> | undefined,
  choose: (keyPath: string[]) => MergeSide,
  onConflict: (keyPath: string[], localVal: unknown, remoteVal: unknown, winner: MergeSide) => void,
  prefix: string[] = [],
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  for (const key of unionKeys(base, local, remote)) {
    const b = has(base, key) ? base![key] : undefined;
    const l = has(local, key) ? local![key] : undefined;
    const r = has(remote, key) ? remote![key] : undefined;
    if (sameMeta(l, r)) { if (l !== undefined) result[key] = l; continue; }
    if (sameMeta(l, b)) { if (r !== undefined) result[key] = r; continue; }
    if (sameMeta(r, b)) { if (l !== undefined) result[key] = l; continue; }
    if (isPlainObject(l) && isPlainObject(r)) {
      result[key] = mergePlainRecord(isPlainObject(b) ? b : undefined, l, r, choose, onConflict, [...prefix, key]);
      continue;
    }
    const keyPath = [...prefix, key];
    const winner = choose(keyPath);
    onConflict(keyPath, l, r, winner);
    const chosen = winner === 'local' ? l : r;
    if (chosen !== undefined) result[key] = chosen;
  }
  return result;
}

/** A header that ended its file has no line break after `---`; a body the other side added starts on the next line. */
const withBody = (header: string, body: string) =>
  header + (header && !header.endsWith('\n') && body ? (header.includes('\r\n') ? '\r\n' : '\n') : '') + body;

/**
 * 3-way merge of a Markdown document: merges valid YAML frontmatter key by key and the Markdown body line by line.
 * Preserves the exact raw frontmatter when only one side changed it, avoiding unnecessary YAML reformatting.
 */
export function mergeMarkdown(
  base: string,
  local: string,
  remote: string,
  prefer: MergeSide = 'remote',
  chooseField?: (field?: string, fallback?: MergeSide) => MergeSide,
): {
  text: string;
  conflicts: { field?: string; local?: unknown; remote?: unknown; winner: MergeSide }[];
} {
  if (local === remote) return { text: local, conflicts: [] };
  if (local === base) return { text: remote, conflicts: [] };
  if (remote === base) return { text: local, conflicts: [] };
  const pick = (field?: string, fallback: MergeSide = prefer) => chooseField?.(field, fallback) ?? fallback;
  const b = parseMarkdownForMerge(base);
  const l = parseMarkdownForMerge(local);
  const r = parseMarkdownForMerge(remote);
  const byLine = () => {
    const side = pick(undefined);
    const merged = mergeTextLines(base, local, remote, side);
    // Lines that merge cleanly can still make a header nobody can read, such as one with a field twice. If both sides
    // were readable, one side's header is taken whole, as a conflict that covers the body's conflicts too.
    if (l.meta !== 'invalid' && r.meta !== 'invalid') {
      const { meta } = parseMarkdownForMerge(merged.text);
      if (meta === 'invalid' || (!meta && l.meta && r.meta)) {
        const body = mergeTextLines(b.body, l.body, r.body, side).text;
        return { text: withBody((side === 'local' ? l : r).rawHeader ?? '', body), conflicts: [{ winner: side }] };
      }
    }
    return { text: merged.text, conflicts: merged.conflicted ? [{ winner: side }] : [] };
  };
  // Only headers that would be compared count: one that a single side has is taken as it is, whatever it holds.
  const opaque = (x: ParsedMarkdown, y: ParsedMarkdown) => !!x.meta && !!y.meta && !(plainMeta(x.meta) && plainMeta(y.meta));
  if (b.meta === 'invalid' || l.meta === 'invalid' || r.meta === 'invalid' ||
    opaque(l, r) || (!sameMeta(l.meta, r.meta) && (opaque(l, b) || opaque(r, b))) || (!b.rawHeader && !l.rawHeader && !r.rawHeader)) {
    return byLine();
  }
  const conflicts: { field?: string; local?: unknown; remote?: unknown; winner: MergeSide }[] = [];
  let header = '';
  const bMeta = b.meta;
  const lMeta = l.meta;
  const rMeta = r.meta;
  if (sameMeta(lMeta, rMeta)) {
    header = (prefer === 'local' ? l.rawHeader : r.rawHeader) ?? l.rawHeader ?? r.rawHeader ?? '';
  } else if (sameMeta(lMeta, bMeta)) {
    header = r.rawHeader ?? '';
  } else if (sameMeta(rMeta, bMeta)) {
    header = l.rawHeader ?? '';
  } else if (!lMeta || !rMeta) {
    // One side removed the header while the other edited it: default to keeping the edited header unless chosen otherwise.
    const winner = pick('frontmatter', lMeta ? 'local' : 'remote');
    conflicts.push({ field: 'frontmatter', local: lMeta ? 'Edited' : 'Removed', remote: rMeta ? 'Edited' : 'Removed', winner });
    header = (winner === 'local' ? l.rawHeader : r.rawHeader) ?? '';
  } else {
    // A collection as a key cannot be written back. Whether the merged header has one is asked for both sides of every
    // conflict, so that a choice made in one never turns it into another conflict.
    const names = [...l.collectionKeys ?? [], ...r.collectionKeys ?? []];
    if (names.length && (['local', 'remote'] as const).some((side) =>
      hasKeyIn(mergePlainRecord(bMeta, lMeta, rMeta, () => side, () => {}), names))) return byLine();
    const mergedMeta = mergePlainRecord(bMeta, lMeta, rMeta, (keyPath) => pick(keyPath.join('.')), (keyPath, lv, rv, winner) => {
      conflicts.push({ field: keyPath.join('.'), local: lv, remote: rv, winner });
    });
    const nl = (prefer === 'local' ? l.newline : r.newline);
    const bodyYaml = Object.keys(mergedMeta).length ? stringify(mergedMeta).replace(/\r?\n/g, nl) : '';
    const trailing = bodyYaml && !bodyYaml.endsWith(nl) ? nl : '';
    header = `---${nl}${bodyYaml}${trailing}---${nl}`;
  }
  const bodySide = pick(undefined);
  const bodyMerged = mergeTextLines(b.body, l.body, r.body, bodySide);
  if (bodyMerged.conflicted) conflicts.push({ winner: bodySide });
  return { text: withBody(header, bodyMerged.text), conflicts };
}

// --- Structured project.json & photos.json 3-way merge ---

type MergeCtx = { prefer: MergeSide; byId?: Readonly<Record<string, MergeSide>>; conflicts: MergeConflict[] };

function chooseSide(ctx: MergeCtx, kind: MergeConflictKind, path: readonly string[], fallback: MergeSide = ctx.prefer): MergeSide {
  const id = conflictId(kind, path);
  return ctx.byId && Object.hasOwn(ctx.byId, id) ? ctx.byId[id] : fallback;
}

function recordConflict(
  ctx: MergeCtx,
  kind: MergeConflictKind,
  path: string[],
  location: string,
  { label, localSummary, remoteSummary, winner }: { label?: string; localSummary: string; remoteSummary: string; winner: MergeSide },
) {
  ctx.conflicts.push({
    id: conflictId(kind, path),
    kind,
    location,
    label: label ?? location,
    localSummary,
    remoteSummary,
    path,
    winner,
  });
}

function mergeAtomic<T>(ctx: MergeCtx, kind: MergeConflictKind, path: string[], location: string, base: T, local: T, remote: T): T {
  if (same(local, remote)) return local;
  if (same(local, base)) return remote;
  if (same(remote, base)) return local;
  const winner = chooseSide(ctx, kind, path);
  recordConflict(ctx, kind, path, location, {
    label: conflictDetail(location, local, remote, winner),
    localSummary: summarizeValue(local, 'This Mac’s version'),
    remoteSummary: summarizeValue(remote, 'Other Mac’s version'),
    winner,
  });
  return winner === 'local' ? local : remote;
}

/** Whether a parameter value is a list of items with unique string `id`s (src/parameters.ts). */
function isIdItemList(value: unknown): value is (Record<string, unknown> & { id: string })[] {
  if (!Array.isArray(value)) return false;
  const seen = new Set<string>();
  for (const item of value) {
    if (!isPlainObject(item) || typeof item.id !== 'string' || !item.id || seen.has(item.id)) return false;
    seen.add(item.id);
  }
  return true;
}

function mergeListParameter(
  ctx: MergeCtx,
  kind: MergeConflictKind,
  path: string[],
  label: string,
  base: (Record<string, unknown> & { id: string })[],
  local: (Record<string, unknown> & { id: string })[],
  remote: (Record<string, unknown> & { id: string })[],
): Record<string, unknown>[] {
  const bMap = new Map(base.map((item) => [item.id, item]));
  const lMap = new Map(local.map((item) => [item.id, item]));
  const rMap = new Map(remote.map((item) => [item.id, item]));
  const allIds = new Set([...bMap.keys(), ...lMap.keys(), ...rMap.keys()]);
  const kept = new Set<string>();
  const mergedItems = new Map<string, Record<string, unknown>>();
  for (const id of allIds) {
    const b = bMap.get(id);
    const l = lMap.get(id);
    const r = rMap.get(id);
    if (l && r) {
      kept.add(id);
      mergedItems.set(id, mergePlainRecord(b, l, r, (fieldPath) => chooseSide(ctx, kind, [...path, id, ...fieldPath]), (fieldPath, lv, rv, winner) => {
        const loc = `${label} [${id}] → ${fieldPath.join('.')}`;
        recordConflict(ctx, kind, [...path, id, ...fieldPath], loc, {
          label: conflictDetail(loc, lv, rv, winner),
          localSummary: summarizeValue(lv, 'This Mac’s value'),
          remoteSummary: summarizeValue(rv, 'Other Mac’s value'),
          winner,
        });
      }));
    } else if (l && !r) {
      if (!b) { kept.add(id); mergedItems.set(id, l); }
      else if (!same(l, b)) {
        const winner = chooseSide(ctx, kind, [...path, id], 'local');
        if (winner === 'local') { kept.add(id); mergedItems.set(id, l); }
        recordConflict(ctx, kind, [...path, id], `${label} [${id}]`, {
          label: `${label} [${id}] (deleted on other Mac, edited here; ${winner === 'local' ? 'kept' : 'deleted'})`,
          localSummary: 'Edited on this Mac',
          remoteSummary: 'Deleted',
          winner,
        });
      }
    } else if (r && !l) {
      if (!b) { kept.add(id); mergedItems.set(id, r); }
      else if (!same(r, b)) {
        const winner = chooseSide(ctx, kind, [...path, id], 'remote');
        if (winner === 'remote') { kept.add(id); mergedItems.set(id, r); }
        recordConflict(ctx, kind, [...path, id], `${label} [${id}]`, {
          label: `${label} [${id}] (deleted here, edited on other Mac; ${winner === 'remote' ? 'kept' : 'deleted'})`,
          localSummary: 'Deleted',
          remoteSummary: 'Edited on other Mac',
          winner,
        });
      }
    }
  }
  const orderWinner = chooseSide(ctx, kind, path);
  const ordered = mergeIdSequence(base.map((i) => i.id), local.map((i) => i.id), remote.map((i) => i.id), { kept, prefer: orderWinner });
  if (ordered.conflicted) {
    recordConflict(ctx, kind, path, `${label} order`, {
      localSummary: 'This Mac’s order',
      remoteSummary: 'Other Mac’s order',
      winner: orderWinner,
    });
  }
  return ordered.ids.map((id) => mergedItems.get(id)!);
}

function mergeValues(
  ctx: MergeCtx,
  kind: MergeConflictKind,
  path: string[],
  scopeLabel: string,
  base: Record<string, unknown> | undefined,
  local: Record<string, unknown> | undefined,
  remote: Record<string, unknown> | undefined,
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  for (const key of unionKeys(base, local, remote)) {
    const b = has(base, key) ? base![key] : undefined;
    const l = has(local, key) ? local![key] : undefined;
    const r = has(remote, key) ? remote![key] : undefined;
    if (same(l, r)) { if (l !== undefined) result[key] = l; continue; }
    if (same(l, b)) { if (r !== undefined) result[key] = r; continue; }
    if (same(r, b)) { if (l !== undefined) result[key] = l; continue; }
    if (isIdItemList(l) && isIdItemList(r) && (b === undefined || isIdItemList(b))) {
      result[key] = mergeListParameter(ctx, kind, [...path, key], `${scopeLabel} → ${key}`, b ?? [], l, r);
      continue;
    }
    const chosen = mergeAtomic(ctx, kind, [...path, key], `${scopeLabel} → ${key}`, b, l, r);
    if (chosen !== undefined) result[key] = chosen;
  }
  return result;
}

const boxKnownKeys = new Set(['photo', 'text', 'crops', 'focus', 'rotation', 'mirror', 'params']);
const boxDisplayKeys = ['crops', 'focus', 'rotation', 'mirror'] as const;

function boxAssignment(box: Record<string, unknown> | undefined): string {
  if (!box) return 'empty';
  if (typeof box.photo === 'string') return 'photo:' + box.photo;
  if (typeof box.text === 'string') return 'text:' + box.text;
  return 'empty';
}

function boxDisplaySlice(box: Record<string, unknown> | undefined) {
  if (!box) return undefined;
  const slice: Record<string, unknown> = {};
  for (const key of boxDisplayKeys) if (has(box, key) && box[key] !== undefined) slice[key] = box[key];
  return Object.keys(slice).length ? slice : undefined;
}

function mergeBox(
  ctx: MergeCtx,
  path: string[],
  label: string,
  base: Record<string, unknown> | undefined,
  local: Record<string, unknown> | undefined,
  remote: Record<string, unknown> | undefined,
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  const bAssign = boxAssignment(base);
  const lAssign = boxAssignment(local);
  const rAssign = boxAssignment(remote);
  const bDisp = boxDisplaySlice(base);
  const lDisp = boxDisplaySlice(local);
  const rDisp = boxDisplaySlice(remote);

  const assignContentFrom = (side: Record<string, unknown> | undefined) => {
    if (!side) return;
    if (typeof side.photo === 'string') {
      result.photo = side.photo;
      for (const key of boxDisplayKeys) if (has(side, key) && side[key] !== undefined) result[key] = side[key];
    } else if (typeof side.text === 'string') {
      result.text = side.text;
    }
  };

  if (lAssign === rAssign) {
    if (lAssign.startsWith('photo:')) {
      result.photo = local!.photo;
      // Same photo on both sides: merge crops per layout ID, plus focus/rotation/mirror independently.
      const bCrops = isPlainObject(base?.crops) ? base!.crops : undefined;
      const lCrops = isPlainObject(local?.crops) ? local!.crops : undefined;
      const rCrops = isPlainObject(remote?.crops) ? remote!.crops : undefined;
      const mergedCrops: Record<string, unknown> = {};
      for (const layoutId of unionKeys(bCrops, lCrops, rCrops)) {
        const chosen = mergeAtomic(ctx, 'box', [...path, 'crops', layoutId], `${label} → crop (${layoutId})`,
          bCrops?.[layoutId], lCrops?.[layoutId], rCrops?.[layoutId]);
        if (chosen !== undefined) mergedCrops[layoutId] = chosen;
      }
      if (Object.keys(mergedCrops).length) result.crops = mergedCrops;
      for (const field of ['focus', 'rotation', 'mirror'] as const) {
        const chosen = mergeAtomic(ctx, 'box', [...path, field], `${label} → ${field}`, base?.[field], local?.[field], remote?.[field]);
        if (chosen !== undefined) result[field] = chosen;
      }
    } else if (lAssign.startsWith('text:')) {
      result.text = local!.text;
    }
  } else if (lAssign === bAssign) {
    // Remote changed assignment; check if local also edited photo display settings of the replaced photo.
    if (!same(lDisp, bDisp)) {
      const winner = chooseSide(ctx, 'box', path);
      recordConflict(ctx, 'box', path, label, {
        label: `${label} (replaced on other Mac, adjusted here)`,
        localSummary: summarizeAssignment(lAssign) + ' (adjusted)',
        remoteSummary: summarizeAssignment(rAssign),
        winner,
      });
      assignContentFrom(winner === 'local' ? local : remote);
    } else {
      assignContentFrom(remote);
    }
  } else if (rAssign === bAssign) {
    if (!same(rDisp, bDisp)) {
      const winner = chooseSide(ctx, 'box', path);
      recordConflict(ctx, 'box', path, label, {
        label: `${label} (replaced here, adjusted on other Mac)`,
        localSummary: summarizeAssignment(lAssign),
        remoteSummary: summarizeAssignment(rAssign) + ' (adjusted)',
        winner,
      });
      assignContentFrom(winner === 'local' ? local : remote);
    } else {
      assignContentFrom(local);
    }
  } else {
    const winner = chooseSide(ctx, 'box', path);
    recordConflict(ctx, 'box', path, label, {
      label: conflictDetail(label, summarizeAssignment(lAssign), summarizeAssignment(rAssign), winner),
      localSummary: summarizeAssignment(lAssign),
      remoteSummary: summarizeAssignment(rAssign),
      winner,
    });
    assignContentFrom(winner === 'local' ? local : remote);
  }

  // Box params always merge key-by-key.
  result.params = mergeValues(ctx, 'box-param', [...path, 'params'], label,
    isPlainObject(base?.params) ? base!.params : undefined,
    isPlainObject(local?.params) ? local!.params : undefined,
    isPlainObject(remote?.params) ? remote!.params : undefined);

  // Preserve and merge any unknown keys on the box.
  for (const key of unionKeys(base, local, remote)) {
    if (boxKnownKeys.has(key)) continue;
    const chosen = mergeAtomic(ctx, 'box', [...path, key], `${label} → ${key}`, base?.[key], local?.[key], remote?.[key]);
    if (chosen !== undefined) result[key] = chosen;
  }
  return result;
}

const layoutKnownKeys = new Set(['definition', 'params', 'boxes', 'elements', 'sets']);

function mergeLayoutState(
  ctx: MergeCtx,
  { path, scopeLabel, fieldKind, paramKind }: { path: string[]; scopeLabel: string; fieldKind: MergeConflictKind; paramKind: MergeConflictKind },
  base: Record<string, unknown> | undefined,
  local: Record<string, unknown> | undefined,
  remote: Record<string, unknown> | undefined,
  skipKeys: ReadonlySet<string> = new Set(),
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  const def = mergeAtomic(ctx, fieldKind, [...path, 'definition'], `${scopeLabel} → layout`, base?.definition, local?.definition, remote?.definition);
  if (def !== undefined) result.definition = def;

  result.params = mergeValues(ctx, paramKind, [...path, 'params'], scopeLabel,
    isPlainObject(base?.params) ? base!.params : undefined,
    isPlainObject(local?.params) ? local!.params : undefined,
    isPlainObject(remote?.params) ? remote!.params : undefined);

  // Merge boxes by ID.
  const bBoxes = isPlainObject(base?.boxes) ? base!.boxes : {};
  const lBoxes = isPlainObject(local?.boxes) ? local!.boxes : {};
  const rBoxes = isPlainObject(remote?.boxes) ? remote!.boxes : {};
  const boxes: Record<string, unknown> = {};
  for (const boxId of unionKeys(bBoxes, lBoxes, rBoxes)) {
    const bBox = isPlainObject(bBoxes[boxId]) ? bBoxes[boxId] as Record<string, unknown> : undefined;
    const lBox = isPlainObject(lBoxes[boxId]) ? lBoxes[boxId] as Record<string, unknown> : undefined;
    const rBox = isPlainObject(rBoxes[boxId]) ? rBoxes[boxId] as Record<string, unknown> : undefined;
    if (same(lBox, rBox)) { if (lBox !== undefined) boxes[boxId] = lBox; continue; }
    if (same(lBox, bBox)) { if (rBox !== undefined) boxes[boxId] = rBox; continue; }
    if (same(rBox, bBox)) { if (lBox !== undefined) boxes[boxId] = lBox; continue; }
    if (!lBox || !rBox) {
      // One side removed the box entry while the other modified it: default to keeping the modified box.
      const winner = chooseSide(ctx, 'box', [...path, 'boxes', boxId], lBox ? 'local' : 'remote');
      recordConflict(ctx, 'box', [...path, 'boxes', boxId], `${scopeLabel} → box “${boxId}”`, {
        label: `${scopeLabel} → box “${boxId}” (removed on one Mac, edited on the other; ${(winner === 'local' ? lBox : rBox) ? 'kept' : 'removed'})`,
        localSummary: lBox ? 'Edited on this Mac' : 'Removed',
        remoteSummary: rBox ? 'Edited on other Mac' : 'Removed',
        winner,
      });
      const chosen = winner === 'local' ? lBox : rBox;
      if (chosen) boxes[boxId] = chosen;
      continue;
    }
    boxes[boxId] = mergeBox(ctx, [...path, 'boxes', boxId], `${scopeLabel} → box “${boxId}”`, bBox, lBox, rBox);
  }
  result.boxes = boxes;

  // Photo sets (issue 423): each set's order of item keys merges as a sequence over the items whose box survived the
  // merge above (`kept`, as list items and spreads do), so an item is in both `sets` and `boxes` or in neither. One
  // removed on one Mac and edited on the other stays exactly when its box does, where the Mac that kept it had it.
  // An item always holds a photo, so one whose merged box has none leaves its set, and its box goes with it; a set
  // left without items has no entry, and a state without sets no `sets`.
  const bSets = isPlainObject(base?.sets) ? base!.sets : {};
  const lSets = isPlainObject(local?.sets) ? local!.sets : {};
  const rSets = isPlainObject(remote?.sets) ? remote!.sets : {};
  const members = (sets: Record<string, unknown>, set: string) => Array.isArray(sets[set]) ? (sets[set] as unknown[]).filter((key): key is string => typeof key === 'string') : [];
  const sets: Record<string, string[]> = {};
  const placed = new Set<string>();
  for (const set of unionKeys(bSets, lSets, rSets)) {
    const b = members(bSets, set), l = members(lSets, set), r = members(rSets, set);
    for (const key of [...b, ...l, ...r]) {
      const box = has(boxes, key) && isPlainObject(boxes[key]) ? boxes[key] as Record<string, unknown> : undefined;
      if (box && (typeof box.photo !== 'string' || !box.photo)) delete boxes[key];
    }
    const kept = new Set([...l, ...r].filter((key) => has(boxes, key) && !placed.has(key)));
    const orderWinner = chooseSide(ctx, fieldKind, [...path, 'sets', set]);
    const ordered = mergeIdSequence(b, l, r, { kept, prefer: orderWinner });
    if (ordered.conflicted) {
      recordConflict(ctx, fieldKind, [...path, 'sets', set], `${scopeLabel} → photo set “${set}” order`, {
        localSummary: 'This Mac’s order',
        remoteSummary: 'Other Mac’s order',
        winner: orderWinner,
      });
    }
    // A key is an item of one set of a state at most once (`kept` leaves out those an earlier set took).
    for (const key of ordered.ids) placed.add(key);
    if (ordered.ids.length) sets[set] = ordered.ids;
  }
  if (Object.keys(sets).length) result.sets = sets;

  // Merge elements by ID.
  const bEls = isPlainObject(base?.elements) ? base!.elements : {};
  const lEls = isPlainObject(local?.elements) ? local!.elements : {};
  const rEls = isPlainObject(remote?.elements) ? remote!.elements : {};
  const elements: Record<string, unknown> = {};
  for (const elId of unionKeys(bEls, lEls, rEls)) {
    const bEl = isPlainObject(bEls[elId]) ? bEls[elId] as Record<string, unknown> : undefined;
    const lEl = isPlainObject(lEls[elId]) ? lEls[elId] as Record<string, unknown> : undefined;
    const rEl = isPlainObject(rEls[elId]) ? rEls[elId] as Record<string, unknown> : undefined;
    if (same(lEl, rEl)) { if (lEl !== undefined) elements[elId] = lEl; continue; }
    if (same(lEl, bEl)) { if (rEl !== undefined) elements[elId] = rEl; continue; }
    if (same(rEl, bEl)) { if (lEl !== undefined) elements[elId] = lEl; continue; }
    if (!lEl || !rEl) {
      const winner = chooseSide(ctx, 'element-param', [...path, 'elements', elId], lEl ? 'local' : 'remote');
      recordConflict(ctx, 'element-param', [...path, 'elements', elId], `${scopeLabel} → element “${elId}”`, {
        label: `${scopeLabel} → element “${elId}” (removed on one Mac, edited on the other; ${(winner === 'local' ? lEl : rEl) ? 'kept' : 'removed'})`,
        localSummary: lEl ? 'Edited on this Mac' : 'Removed',
        remoteSummary: rEl ? 'Edited on other Mac' : 'Removed',
        winner,
      });
      const chosen = winner === 'local' ? lEl : rEl;
      if (chosen) elements[elId] = chosen;
      continue;
    }
    const mergedEl: Record<string, unknown> = {
      params: mergeValues(ctx, 'element-param', [...path, 'elements', elId, 'params'], `${scopeLabel} → ${elId}`,
        isPlainObject(bEl?.params) ? bEl!.params : undefined,
        isPlainObject(lEl.params) ? lEl.params : undefined,
        isPlainObject(rEl.params) ? rEl.params : undefined),
    };
    for (const key of unionKeys(bEl, lEl, rEl)) {
      if (key === 'params') continue;
      const chosen = mergeAtomic(ctx, 'element-param', [...path, 'elements', elId, key], `${scopeLabel} → ${elId} → ${key}`, bEl?.[key], lEl[key], rEl[key]);
      if (chosen !== undefined) mergedEl[key] = chosen;
    }
    elements[elId] = mergedEl;
  }
  result.elements = elements;

  // Unknown keys on the layout state.
  for (const key of unionKeys(base, local, remote)) {
    if (layoutKnownKeys.has(key) || skipKeys.has(key)) continue;
    const chosen = mergeAtomic(ctx, fieldKind, [...path, key], `${scopeLabel} → ${key}`, base?.[key], local?.[key], remote?.[key]);
    if (chosen !== undefined) result[key] = chosen;
  }
  return result;
}

/** Merges `displaced` arrays as multisets by canonical signature so neither side's set-aside content is dropped. */
function mergeDisplaced(base: unknown, local: unknown, remote: unknown): unknown[] | undefined {
  const b = Array.isArray(base) ? base : [];
  const l = Array.isArray(local) ? local : [];
  const r = Array.isArray(remote) ? remote : [];
  if (same(l, r)) return l.length ? l : undefined;
  if (same(l, b)) return r.length ? r : undefined;
  if (same(r, b)) return l.length ? l : undefined;
  const count = (items: unknown[]) => {
    const counts = new Map<string, number>();
    for (const item of items) { const key = canonicalJson(item); counts.set(key, (counts.get(key) ?? 0) + 1); }
    return counts;
  };
  const bCount = count(b);
  const lCount = count(l);
  const rCount = count(r);
  const desired = new Map<string, number>();
  const sample = new Map<string, unknown>();
  for (const item of [...r, ...l, ...b]) { const key = canonicalJson(item); if (!sample.has(key)) sample.set(key, item); }
  for (const key of new Set([...bCount.keys(), ...lCount.keys(), ...rCount.keys()])) {
    const bc = bCount.get(key) ?? 0;
    const lc = lCount.get(key) ?? 0;
    const rc = rCount.get(key) ?? 0;
    const total = Math.max(0, bc + (lc - bc) + (rc - bc));
    if (total > 0) desired.set(key, total);
  }
  const out: unknown[] = [];
  const emitted = new Map<string, number>();
  for (const item of [...r, ...l]) {
    const key = canonicalJson(item);
    const want = desired.get(key) ?? 0;
    const have = emitted.get(key) ?? 0;
    if (have < want) { out.push(item); emitted.set(key, have + 1); }
  }
  return out.length ? out : undefined;
}

const spreadExtraKeys = new Set(['id', 'pages', 'split', 'displaced']);

function mergeSpread(
  ctx: MergeCtx,
  spreadId: string,
  base: Record<string, unknown> | undefined,
  local: Record<string, unknown>,
  remote: Record<string, unknown>,
): Record<string, unknown> {
  const scopeLabel = `Spread “${spreadId}”`;
  const path = ['spreads', spreadId];
  const merged = mergeLayoutState(ctx, { path, scopeLabel, fieldKind: 'spread-field', paramKind: 'spread-param' }, base, local, remote, spreadExtraKeys);
  const result: Record<string, unknown> = { id: spreadId, ...merged };

  // Merge `pages` (left and right independently).
  const bPages = isPlainObject(base?.pages) ? base!.pages : undefined;
  const lPages = isPlainObject(local.pages) ? local.pages : undefined;
  const rPages = isPlainObject(remote.pages) ? remote.pages : undefined;
  if (bPages || lPages || rPages) {
    const pages: Record<string, unknown> = {};
    for (const side of ['left', 'right'] as const) {
      const bp = isPlainObject(bPages?.[side]) ? bPages![side] as Record<string, unknown> : undefined;
      const lp = isPlainObject(lPages?.[side]) ? lPages![side] as Record<string, unknown> : undefined;
      const rp = isPlainObject(rPages?.[side]) ? rPages![side] as Record<string, unknown> : undefined;
      if (same(lp, rp)) { if (lp !== undefined) pages[side] = lp; continue; }
      if (same(lp, bp)) { if (rp !== undefined) pages[side] = rp; continue; }
      if (same(rp, bp)) { if (lp !== undefined) pages[side] = lp; continue; }
      if (!lp || !rp) {
        const winner = chooseSide(ctx, 'spread-field', [...path, 'pages', side], lp ? 'local' : 'remote');
        recordConflict(ctx, 'spread-field', [...path, 'pages', side], `${scopeLabel} (${side} page)`, {
          label: `${scopeLabel} (${side} page: removed on one Mac, edited on the other; ${(winner === 'local' ? lp : rp) ? 'kept' : 'removed'})`,
          localSummary: lp ? 'Edited on this Mac' : 'Removed',
          remoteSummary: rp ? 'Edited on other Mac' : 'Removed',
          winner,
        });
        const chosen = winner === 'local' ? lp : rp;
        if (chosen) pages[side] = chosen;
        continue;
      }
      pages[side] = mergeLayoutState(ctx, { path: [...path, 'pages', side], scopeLabel: `${scopeLabel} (${side} page)`, fieldKind: 'spread-field', paramKind: 'spread-param' }, bp, lp, rp);
    }
    for (const key of unionKeys(bPages, lPages, rPages)) {
      if (key === 'left' || key === 'right') continue;
      const chosen = mergeAtomic(ctx, 'spread-field', [...path, 'pages', key], `${scopeLabel} → pages → ${key}`, bPages?.[key], lPages?.[key], rPages?.[key]);
      if (chosen !== undefined) pages[key] = chosen;
    }
    if (Object.keys(pages).length) result.pages = pages;
  }

  const split = mergeAtomic(ctx, 'spread-field', [...path, 'split'], `${scopeLabel} → page layout mode`, base?.split, local.split, remote.split);
  if (split === true && isPlainObject(result.pages) && (result.pages.left || result.pages.right)) result.split = true;

  const displaced = mergeDisplaced(base?.displaced, local.displaced, remote.displaced);
  if (displaced) result.displaced = displaced;

  return result;
}

/** Portable form of a text/file source reference so linked paths never falsely collide across Macs. */
const portableSourceRef = (ref: unknown) =>
  isPlainObject(ref) && ref.linked === true ? { linked: true, ...(textDialectId(ref) ? { dialect: textDialectId(ref) } : {}) } : ref;

// The path of a reference to a file in the book, which a text in a dialect names in an object.
const ownedPath = (ref: unknown) => typeof ref === 'string' ? ref : isPlainObject(ref) && ref.linked !== true && typeof ref.path === 'string' ? ref.path : undefined;

function mergeSourceRefMap(
  ctx: MergeCtx,
  kind: 'text-ref' | 'file-ref',
  section: 'texts' | 'files',
  base: Record<string, unknown> | undefined,
  local: Record<string, unknown> | undefined,
  remote: Record<string, unknown> | undefined,
  chosenRemoved: Set<string>,
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  const noun = section === 'texts' ? 'Text' : 'File';
  for (const id of unionKeys(base, local, remote)) {
    const b = has(base, id) ? base![id] : undefined;
    const l = has(local, id) ? local![id] : undefined;
    const r = has(remote, id) ? remote![id] : undefined;
    const bp = portableSourceRef(b);
    const lp = portableSourceRef(l);
    const rp = portableSourceRef(r);
    if (same(lp, rp)) {
      const chosen = ctx.prefer === 'local' ? (l ?? r) : (r ?? l);
      if (chosen !== undefined) result[id] = chosen;
      continue;
    }
    if (same(lp, bp)) { if (r !== undefined) result[id] = r; continue; }
    if (same(rp, bp)) { if (l !== undefined) result[id] = l; continue; }
    if (l === undefined || r === undefined) {
      const winner = chooseSide(ctx, kind, [section, id], l !== undefined ? 'local' : 'remote');
      recordConflict(ctx, kind, [section, id], `${noun} “${id}”`, {
        label: `${noun} “${id}” (deleted on one Mac, changed on the other; ${(winner === 'local' ? l : r) !== undefined ? 'kept' : 'deleted'})`,
        localSummary: l !== undefined ? 'Edited on this Mac' : 'Deleted',
        remoteSummary: r !== undefined ? 'Edited on other Mac' : 'Deleted',
        winner,
      });
      const chosen = winner === 'local' ? l : r;
      if (chosen !== undefined) result[id] = chosen;
      else chosenRemoved.add(id);
      continue;
    }
    const winner = chooseSide(ctx, kind, [section, id]);
    recordConflict(ctx, kind, [section, id], `${noun} “${id}” source`, {
      localSummary: summarizeSource(ownedPath(l), 'Linked on this Mac'),
      remoteSummary: summarizeSource(ownedPath(r), 'Linked on other Mac'),
      winner,
    });
    result[id] = winner === 'local' ? l : r;
  }
  return result;
}

/** Splits a `photos.json` entry into its locator fields and metadata/unknown fields for independent merging. */
function splitPhotoEntry(entry: Record<string, unknown> | undefined): {
  locatorFields: Record<string, unknown>;
  portableLocator: Record<string, unknown>;
  meta: Record<string, unknown>;
} | undefined {
  if (!entry) return undefined;
  const locator = readLocator(entry);
  const fieldNames = new Set(locator ? locatorKindOf(locator).fields : ['path', 'linked']);
  const locatorFields: Record<string, unknown> = {};
  const meta: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(entry)) {
    if (fieldNames.has(key)) locatorFields[key] = value;
    else meta[key] = value;
  }
  const portable = portableEntry(entry);
  const portableLocator: Record<string, unknown> = {};
  for (const key of Object.keys(portable)) {
    if (!Object.hasOwn(meta, key)) portableLocator[key] = portable[key];
  }
  return { locatorFields, portableLocator, meta };
}

function mergePhotos(
  ctx: MergeCtx,
  base: Record<string, unknown>,
  local: Record<string, unknown>,
  remote: Record<string, unknown>,
  chosenRemoved: Set<string>,
): Record<string, unknown> {
  const result: Record<string, unknown> = {};
  for (const id of unionKeys(base, local, remote)) {
    const bRaw = isPlainObject(base[id]) ? base[id] as Record<string, unknown> : undefined;
    const lRaw = isPlainObject(local[id]) ? local[id] as Record<string, unknown> : undefined;
    const rRaw = isPlainObject(remote[id]) ? remote[id] as Record<string, unknown> : undefined;
    const bp = bRaw ? portableEntry(bRaw) : undefined;
    const lp = lRaw ? portableEntry(lRaw) : undefined;
    const rp = rRaw ? portableEntry(rRaw) : undefined;
    if (same(lp, rp)) {
      const chosen = ctx.prefer === 'local' ? (lRaw ?? rRaw) : (rRaw ?? lRaw);
      if (chosen !== undefined) result[id] = chosen;
      continue;
    }
    if (same(lp, bp)) { if (rRaw !== undefined) result[id] = rRaw; continue; }
    if (same(rp, bp)) { if (lRaw !== undefined) result[id] = lRaw; continue; }
    if (!lRaw || !rRaw) {
      // Delete-vs-edit on a photo: default to keeping the edited photo unless explicitly overridden.
      const winner = chooseSide(ctx, 'photo', ['photos', id], lRaw ? 'local' : 'remote');
      recordConflict(ctx, 'photo', ['photos', id], `Photo “${id}”`, {
        label: `Photo “${id}” (removed on one Mac, edited on the other; ${(winner === 'local' ? lRaw : rRaw) ? 'kept' : 'removed'})`,
        localSummary: lRaw ? 'Edited on this Mac' : 'Removed',
        remoteSummary: rRaw ? 'Edited on other Mac' : 'Removed',
        winner,
      });
      const chosen = winner === 'local' ? lRaw : rRaw;
      if (chosen) result[id] = chosen;
      else chosenRemoved.add(id);
      continue;
    }
    // Both sides kept the photo and modified it: merge locator and metadata fields independently.
    const bSplit = splitPhotoEntry(bRaw);
    const lSplit = splitPhotoEntry(lRaw)!;
    const rSplit = splitPhotoEntry(rRaw)!;
    let chosenLocator: Record<string, unknown>;
    if (same(lSplit.portableLocator, rSplit.portableLocator)) {
      chosenLocator = ctx.prefer === 'local' ? lSplit.locatorFields : rSplit.locatorFields;
    } else if (same(lSplit.portableLocator, bSplit?.portableLocator)) {
      chosenLocator = rSplit.locatorFields;
    } else if (same(rSplit.portableLocator, bSplit?.portableLocator)) {
      chosenLocator = lSplit.locatorFields;
    } else {
      const winner = chooseSide(ctx, 'photo', ['photos', id, 'locator']);
      recordConflict(ctx, 'photo', ['photos', id, 'locator'], `Photo “${id}” source`, {
        localSummary: summarizeSource(lSplit.locatorFields.path, 'This Mac’s source'),
        remoteSummary: summarizeSource(rSplit.locatorFields.path, 'Other Mac’s source'),
        winner,
      });
      chosenLocator = winner === 'local' ? lSplit.locatorFields : rSplit.locatorFields;
    }
    const mergedMeta: Record<string, unknown> = {};
    for (const key of unionKeys(bSplit?.meta, lSplit.meta, rSplit.meta)) {
      const chosen = mergeAtomic(ctx, 'photo', ['photos', id, key], `Photo “${id}” → ${key}`,
        bSplit?.meta[key], lSplit.meta[key], rSplit.meta[key]);
      if (chosen !== undefined) mergedMeta[key] = chosen;
    }
    result[id] = { ...chosenLocator, ...mergedMeta };
  }
  return result;
}

/** Every photo, text and file ID referenced anywhere in `project` (boxes, displaced boxes, and parameter values). */
function referencedIds(project: Project, known: { photos: ReadonlySet<string>; texts: ReadonlySet<string>; files: ReadonlySet<string> }) {
  const photos = new Set<string>();
  const texts = new Set<string>();
  const files = new Set<string>();
  const inspectBox = (box: BoxState) => {
    if (box.photo) photos.add(box.photo);
    if (box.text) texts.add(box.text);
  };
  if (project.cover) for (const box of Object.values(project.cover.boxes)) inspectBox(box);
  for (const spread of project.spreads) for (const { state } of storedBoxes(spread)) inspectBox(state);
  const recordString = (value: unknown) => {
    if (typeof value !== 'string') return;
    if (known.photos.has(value)) photos.add(value);
    if (known.texts.has(value)) texts.add(value);
    if (known.files.has(value)) files.add(value);
  };
  for (const { values } of parameterValues(project)) {
    for (const value of Object.values(values)) {
      if (Array.isArray(value)) {
        for (const item of value) if (isPlainObject(item)) for (const [k, v] of Object.entries(item)) if (k !== 'id') recordString(v);
      } else {
        recordString(value);
      }
    }
  }
  return { photos, texts, files };
}

/** Clears references in `projectRaw` to photos, texts or files the user explicitly chose to remove. Exported for tests. */
export function stripDeletedReferences(
  projectRaw: Record<string, unknown>,
  removed: { photos: ReadonlySet<string>; texts: ReadonlySet<string>; files: ReadonlySet<string> },
) {
  if (!removed.photos.size && !removed.texts.size && !removed.files.size) return;
  const isRemoved = (value: string) => removed.photos.has(value) || removed.texts.has(value) || removed.files.has(value);
  const cleanParams = (params: Record<string, unknown>) => {
    for (const [key, value] of Object.entries(params)) {
      if (typeof value === 'string' && isRemoved(value)) {
        delete params[key];
      } else if (Array.isArray(value)) {
        for (const item of value) {
          if (!isPlainObject(item)) continue;
          for (const [ik, iv] of Object.entries(item)) {
            if (ik !== 'id' && typeof iv === 'string' && isRemoved(iv)) delete item[ik];
          }
        }
      }
    }
  };
  const cleanBox = (box: Record<string, unknown>) => {
    if (typeof box.photo === 'string' && removed.photos.has(box.photo)) {
      // What only a photo has goes with it, or the box would not validate.
      delete box.photo;
      delete box.crops;
      delete box.focus;
      delete box.rotation;
      delete box.mirror;
    }
    if (typeof box.text === 'string' && removed.texts.has(box.text)) {
      delete box.text;
    }
    if (isPlainObject(box.params)) cleanParams(box.params);
  };
  const cleanLayout = (layout: Record<string, unknown>) => {
    if (isPlainObject(layout.params)) cleanParams(layout.params);
    if (isPlainObject(layout.boxes)) {
      // A photo set's item always holds a photo: one whose photo was removed leaves its set rather than staying empty.
      for (const [key, box] of Object.entries(layout.boxes)) {
        if (isPlainObject(box) && typeof box.photo === 'string' && removed.photos.has(box.photo)) removeSetItem(layout as Parameters<typeof removeSetItem>[0], key);
      }
      for (const box of Object.values(layout.boxes)) if (isPlainObject(box)) cleanBox(box);
    }
    if (isPlainObject(layout.elements)) {
      for (const element of Object.values(layout.elements)) {
        if (isPlainObject(element) && isPlainObject(element.params)) cleanParams(element.params);
      }
    }
  };
  // Content a layout change set aside (`{ from, box, state }`): an item whose photo or text was removed holds nothing
  // and goes.
  const cleanDisplaced = (spread: Record<string, unknown>) => {
    if (!Array.isArray(spread.displaced)) return;
    const kept = spread.displaced.filter((item) => {
      if (!isPlainObject(item) || !isPlainObject(item.state)) return true;
      cleanBox(item.state);
      return item.state.photo !== undefined || item.state.text !== undefined;
    });
    if (kept.length) spread.displaced = kept;
    else delete spread.displaced;
  };
  if (isPlainObject(projectRaw.params)) cleanParams(projectRaw.params);
  if (isPlainObject(projectRaw.cover)) cleanLayout(projectRaw.cover);
  if (Array.isArray(projectRaw.spreads)) {
    for (const spread of projectRaw.spreads) {
      if (!isPlainObject(spread)) continue;
      cleanLayout(spread);
      cleanDisplaced(spread);
      if (isPlainObject(spread.pages)) {
        if (isPlainObject(spread.pages.left)) cleanLayout(spread.pages.left);
        if (isPlainObject(spread.pages.right)) cleanLayout(spread.pages.right);
      }
    }
  }
}

/**
 * Owned `texts/*` paths that both `local` and `remote` modified differently from `base` (and from each other), so
 * the caller knows which text blobs to load before calling `mergeBookStates`.
 */
export function conflictingTextPaths(base: Record<string, string>, local: Record<string, string>, remote: Record<string, string>): string[] {
  const paths: string[] = [];
  for (const path of new Set([...Object.keys(local), ...Object.keys(remote)])) {
    if (!path.startsWith('texts/')) continue;
    const b = base[path], l = local[path], r = remote[path];
    if (l && r && l !== r && l !== b && r !== b) paths.push(path);
  }
  return paths.sort();
}

const projectKnownKeys = new Set(['schemaVersion', 'title', 'bookId', 'importMode', 'template', 'format', 'params', 'texts', 'files', 'cover', 'spreads']);

/**
 * Performs a 3-way structural merge of two diverged book states `(local, remote)` against their common ancestor `base`.
 * Validates the merged `project.json` and `photos.json` (including cross-file referential integrity) before returning;
 * returns `{ ok: false }` if the merged manifests do not pass schema validation.
 */
export function mergeBookStates({ base, local, remote, texts = {}, prefer = 'remote', choices }: MergeBookInput): MergeBookResult {
  const defaultSide = choices?.defaultSide ?? prefer;
  const ctx: MergeCtx = { prefer: defaultSide, byId: choices?.byId, conflicts: [] };
  const bp = base.project;
  const lp = local.project;
  const rp = remote.project;

  // Switching to a completely different template ID is a structural change: fall back cleanly to a conflict copy.
  const bTplId = isPlainObject(bp.template) ? bp.template.id : undefined;
  const lTplId = isPlainObject(lp.template) ? lp.template.id : undefined;
  const rTplId = isPlainObject(rp.template) ? rp.template.id : undefined;
  if (bTplId !== undefined && ((lTplId !== bTplId && rTplId !== lTplId) || (rTplId !== bTplId && lTplId !== rTplId))) {
    return { ok: false, reason: 'Template changed on one or both Macs; falling back to conflict copy.' };
  }

  const mergedProject: Record<string, unknown> = {
    schemaVersion: rp.schemaVersion ?? lp.schemaVersion ?? bp.schemaVersion ?? 1,
    title: mergeAtomic(ctx, 'book-field', ['title'], 'Book title', bp.title, lp.title, rp.title),
  };
  const bookId = lp.bookId ?? rp.bookId ?? bp.bookId;
  if (bookId !== undefined) mergedProject.bookId = bookId;

  const importMode = mergeAtomic(ctx, 'book-field', ['importMode'], 'Import mode', bp.importMode, lp.importMode, rp.importMode);
  if (importMode !== undefined) mergedProject.importMode = importMode;

  const format = mergeAtomic(ctx, 'book-field', ['format'], 'Book format', bp.format, lp.format, rp.format);
  if (format !== undefined) mergedProject.format = format;

  // `template` metadata (`{ id, version, hash?, ...unknown }`).
  const bTpl = isPlainObject(bp.template) ? bp.template : undefined;
  const lTpl = isPlainObject(lp.template) ? lp.template : undefined;
  const rTpl = isPlainObject(rp.template) ? rp.template : undefined;
  const mergedTemplate: Record<string, unknown> = {};
  for (const key of unionKeys(bTpl, lTpl, rTpl)) {
    const chosen = mergeAtomic(ctx, 'book-field', ['template', key], `Template ${key}`, bTpl?.[key], lTpl?.[key], rTpl?.[key]);
    if (chosen !== undefined) mergedTemplate[key] = chosen;
  }
  mergedProject.template = mergedTemplate;

  // Book-level parameters.
  mergedProject.params = mergeValues(ctx, 'book-param', ['params'], 'Book settings',
    isPlainObject(bp.params) ? bp.params : undefined,
    isPlainObject(lp.params) ? lp.params : undefined,
    isPlainObject(rp.params) ? rp.params : undefined);

  const chosenRemoved = { photos: new Set<string>(), texts: new Set<string>(), files: new Set<string>() };

  // `texts` & `files` registries.
  const bTexts = isPlainObject(bp.texts) ? bp.texts : {};
  const lTexts = isPlainObject(lp.texts) ? lp.texts : {};
  const rTexts = isPlainObject(rp.texts) ? rp.texts : {};
  mergedProject.texts = mergeSourceRefMap(ctx, 'text-ref', 'texts', bTexts, lTexts, rTexts, chosenRemoved.texts);

  const bFiles = isPlainObject(bp.files) ? bp.files : {};
  const lFiles = isPlainObject(lp.files) ? lp.files : {};
  const rFiles = isPlainObject(rp.files) ? rp.files : {};
  mergedProject.files = mergeSourceRefMap(ctx, 'file-ref', 'files', bFiles, lFiles, rFiles, chosenRemoved.files);

  // Exterior `cover`.
  const bCover = isPlainObject(bp.cover) ? bp.cover : undefined;
  const lCover = isPlainObject(lp.cover) ? lp.cover : undefined;
  const rCover = isPlainObject(rp.cover) ? rp.cover : undefined;
  if (same(lCover, rCover)) {
    if (lCover !== undefined) mergedProject.cover = lCover;
  } else if (same(lCover, bCover)) {
    if (rCover !== undefined) mergedProject.cover = rCover;
  } else if (same(rCover, bCover)) {
    if (lCover !== undefined) mergedProject.cover = lCover;
  } else if (!lCover || !rCover) {
    const winner = chooseSide(ctx, 'cover', ['cover'], lCover ? 'local' : 'remote');
    recordConflict(ctx, 'cover', ['cover'], 'Cover', {
      label: `Cover (removed on one Mac, edited on the other; ${(winner === 'local' ? lCover : rCover) ? 'kept' : 'removed'})`,
      localSummary: lCover ? 'Edited on this Mac' : 'Removed',
      remoteSummary: rCover ? 'Edited on other Mac' : 'Removed',
      winner,
    });
    const chosen = winner === 'local' ? lCover : rCover;
    if (chosen) mergedProject.cover = chosen;
  } else {
    mergedProject.cover = mergeLayoutState(ctx, { path: ['cover'], scopeLabel: 'Cover', fieldKind: 'cover', paramKind: 'cover' }, bCover, lCover, rCover);
  }

  // `spreads`: merge each spread by ID and merge spread order as operations.
  const spreadsOf = (project: Record<string, unknown>) =>
    Array.isArray(project.spreads) ? project.spreads.filter((s): s is Record<string, unknown> & { id: string } => isPlainObject(s) && typeof s.id === 'string') : [];
  const bSpreads = spreadsOf(bp);
  const lSpreads = spreadsOf(lp);
  const rSpreads = spreadsOf(rp);
  const bSpreadMap = new Map(bSpreads.map((s) => [s.id, s]));
  const lSpreadMap = new Map(lSpreads.map((s) => [s.id, s]));
  const rSpreadMap = new Map(rSpreads.map((s) => [s.id, s]));
  const allSpreadIds = new Set([...bSpreadMap.keys(), ...lSpreadMap.keys(), ...rSpreadMap.keys()]);
  const keptSpreads = new Set<string>();
  const mergedSpreadMap = new Map<string, Record<string, unknown>>();
  for (const id of allSpreadIds) {
    const bs = bSpreadMap.get(id);
    const ls = lSpreadMap.get(id);
    const rs = rSpreadMap.get(id);
    if (ls && rs) {
      keptSpreads.add(id);
      if (same(ls, rs)) mergedSpreadMap.set(id, ls);
      else if (same(ls, bs)) mergedSpreadMap.set(id, rs);
      else if (same(rs, bs)) mergedSpreadMap.set(id, ls);
      else mergedSpreadMap.set(id, mergeSpread(ctx, id, bs, ls, rs));
    } else if (ls && !rs) {
      if (!bs) { keptSpreads.add(id); mergedSpreadMap.set(id, ls); }
      else if (!same(ls, bs)) {
        const winner = chooseSide(ctx, 'spread-delete-edit', ['spreads', id], 'local');
        if (winner === 'local') { keptSpreads.add(id); mergedSpreadMap.set(id, ls); }
        recordConflict(ctx, 'spread-delete-edit', ['spreads', id], `Spread “${id}”`, {
          label: `Spread “${id}” (deleted on other Mac, edited here; ${winner === 'local' ? 'kept' : 'deleted'})`,
          localSummary: 'Edited on this Mac',
          remoteSummary: 'Deleted',
          winner,
        });
      }
    } else if (rs && !ls) {
      if (!bs) { keptSpreads.add(id); mergedSpreadMap.set(id, rs); }
      else if (!same(rs, bs)) {
        const winner = chooseSide(ctx, 'spread-delete-edit', ['spreads', id], 'remote');
        if (winner === 'remote') { keptSpreads.add(id); mergedSpreadMap.set(id, rs); }
        recordConflict(ctx, 'spread-delete-edit', ['spreads', id], `Spread “${id}”`, {
          label: `Spread “${id}” (deleted here, edited on other Mac; ${winner === 'remote' ? 'kept' : 'deleted'})`,
          localSummary: 'Deleted',
          remoteSummary: 'Edited on other Mac',
          winner,
        });
      }
    }
  }
  const orderWinner = chooseSide(ctx, 'spread-order', ['spreads']);
  const orderedSpreads = mergeIdSequence(bSpreads.map((s) => s.id), lSpreads.map((s) => s.id), rSpreads.map((s) => s.id), { kept: keptSpreads, prefer: orderWinner });
  if (orderedSpreads.conflicted) {
    const moved = orderedSpreads.movedConflicts.map((id) => `“${id}”`).join(', ');
    recordConflict(ctx, 'spread-order', ['spreads'], `Spread order (${moved})`, {
      localSummary: 'This Mac’s order',
      remoteSummary: 'Other Mac’s order',
      winner: orderWinner,
    });
  }
  mergedProject.spreads = orderedSpreads.ids.map((id) => mergedSpreadMap.get(id)!);

  // Unknown keys at the root of `project.json`.
  for (const key of unionKeys(bp, lp, rp)) {
    if (projectKnownKeys.has(key)) continue;
    const chosen = mergeAtomic(ctx, 'book-field', [key], `Book ${key}`, bp[key], lp[key], rp[key]);
    if (chosen !== undefined) mergedProject[key] = chosen;
  }

  // Merge `photos.json`.
  const mergedPhotosRaw = mergePhotos(ctx, base.photos, local.photos, remote.photos, chosenRemoved.photos);

  // Validate preliminary manifests before cross-file referential check.
  const preliminaryProject = projectSchema.safeParse(mergedProject);
  if (!preliminaryProject.success) return { ok: false, reason: 'Merged project.json failed validation: ' + preliminaryProject.error.issues[0]?.message };

  // Cross-file referential integrity (ADR 0010, Milestone 2): retain any photo, text or file that one side deleted
  // while the other side placed or referenced it in the merged project, unless the user explicitly chose "Removed"
  // (in which case dangling references to that asset are cleared).
  const known = {
    photos: new Set(unionKeys(base.photos, local.photos, remote.photos)),
    texts: new Set(unionKeys(bTexts, lTexts, rTexts)),
    files: new Set(unionKeys(bFiles, lFiles, rFiles)),
  };
  const refs = referencedIds(preliminaryProject.data, known);
  for (const photoId of refs.photos) {
    if (has(mergedPhotosRaw, photoId) || chosenRemoved.photos.has(photoId)) continue;
    const restored = local.photos[photoId] ?? remote.photos[photoId] ?? base.photos[photoId];
    if (restored !== undefined) {
      const keepingSide: MergeSide = has(local.photos, photoId) ? 'local' : 'remote';
      const winner = chooseSide(ctx, 'photo', ['photos', photoId, 'referenced'], keepingSide);
      if (winner === keepingSide) mergedPhotosRaw[photoId] = restored;
      else chosenRemoved.photos.add(photoId);
      recordConflict(ctx, 'photo', ['photos', photoId, 'referenced'], `Photo “${photoId}”`, {
        label: `Photo “${photoId}” (removed on one Mac, used on the other; ${winner === keepingSide ? 'kept' : 'removed'})`,
        localSummary: has(local.photos, photoId) ? 'Used on this Mac' : 'Removed',
        remoteSummary: has(remote.photos, photoId) ? 'Used on other Mac' : 'Removed',
        winner,
      });
    }
  }
  const mergedTextsRaw = mergedProject.texts as Record<string, unknown>;
  for (const textId of refs.texts) {
    if (has(mergedTextsRaw, textId) || chosenRemoved.texts.has(textId)) continue;
    const restored = lTexts[textId] ?? rTexts[textId] ?? bTexts[textId];
    if (restored !== undefined) {
      const keepingSide: MergeSide = has(lTexts, textId) ? 'local' : 'remote';
      const winner = chooseSide(ctx, 'text-ref', ['texts', textId, 'referenced'], keepingSide);
      if (winner === keepingSide) mergedTextsRaw[textId] = restored;
      else chosenRemoved.texts.add(textId);
      recordConflict(ctx, 'text-ref', ['texts', textId, 'referenced'], `Text “${textId}”`, {
        label: `Text “${textId}” (removed on one Mac, used on the other; ${winner === keepingSide ? 'kept' : 'removed'})`,
        localSummary: has(lTexts, textId) ? 'Used on this Mac' : 'Removed',
        remoteSummary: has(rTexts, textId) ? 'Used on other Mac' : 'Removed',
        winner,
      });
    }
  }
  const mergedFilesRaw = mergedProject.files as Record<string, unknown>;
  for (const fileId of refs.files) {
    if (has(mergedFilesRaw, fileId) || chosenRemoved.files.has(fileId)) continue;
    const restored = lFiles[fileId] ?? rFiles[fileId] ?? bFiles[fileId];
    if (restored !== undefined) {
      const keepingSide: MergeSide = has(lFiles, fileId) ? 'local' : 'remote';
      const winner = chooseSide(ctx, 'file-ref', ['files', fileId, 'referenced'], keepingSide);
      if (winner === keepingSide) mergedFilesRaw[fileId] = restored;
      else chosenRemoved.files.add(fileId);
      recordConflict(ctx, 'file-ref', ['files', fileId, 'referenced'], `File “${fileId}”`, {
        label: `File “${fileId}” (removed on one Mac, used on the other; ${winner === keepingSide ? 'kept' : 'removed'})`,
        localSummary: has(lFiles, fileId) ? 'Used on this Mac' : 'Removed',
        remoteSummary: has(rFiles, fileId) ? 'Used on other Mac' : 'Removed',
        winner,
      });
    }
  }
  stripDeletedReferences(mergedProject, chosenRemoved);

  // Final schema validation with recomputed `schemaVersion`.
  const parsedPhotos = photoIndexSchema.safeParse(mergedPhotosRaw);
  if (!parsedPhotos.success) return { ok: false, reason: 'Merged photos.json failed validation: ' + parsedPhotos.error.issues[0]?.message };
  const parsedProject = projectSchema.safeParse(mergedProject);
  if (!parsedProject.success) return { ok: false, reason: 'Merged project.json failed validation: ' + parsedProject.error.issues[0]?.message };
  const finalProject = withBookFormat(parsedProject.data, parsedPhotos.data);
  const finalPhotos = parsedPhotos.data;

  // Layer 1: Content files (`template/*` + owned referenced `texts/*` and `files/*`).
  const ownedTextPaths = new Set<string>();
  const ownedFilePaths = new Set<string>();
  for (const ref of Object.values(finalProject.texts) as SourceReference[]) if (!sourceLinked(ref)) ownedTextPaths.add(sourcePath(ref));
  for (const ref of Object.values(finalProject.files) as SourceReference[]) if (!sourceLinked(ref)) ownedFilePaths.add(sourcePath(ref));

  const mergedContent: Record<string, MergedContentEntry> = {};

  // Template files: 3-way merge by path; never line-merge executable template code on conflict (ADR 0010).
  const templatePaths = new Set<string>();
  for (const map of [base.content, local.content, remote.content]) {
    for (const path of Object.keys(map)) if (path.startsWith('template/')) templatePaths.add(path);
  }
  for (const path of [...templatePaths].sort()) {
    const b = base.content[path], l = local.content[path], r = remote.content[path];
    if (l === r) { if (l) mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (l === b) { if (r) mergedContent[path] = { source: 'remote', digest: r }; continue; }
    if (r === b) { if (l) mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (!l || !r) {
      // Delete-vs-edit on a template file: default to keeping the edited file unless explicitly overridden.
      const winner = chooseSide(ctx, 'template-file', ['content', path], l ? 'local' : 'remote');
      recordConflict(ctx, 'template-file', ['content', path], path, {
        label: `${path} (deleted on one Mac, edited on the other; ${(winner === 'local' ? l : r) ? 'kept' : 'deleted'})`,
        localSummary: l ? 'Edited on this Mac' : 'Deleted',
        remoteSummary: r ? 'Edited on other Mac' : 'Deleted',
        winner,
      });
      if (winner === 'local' && l) mergedContent[path] = { source: 'local', digest: l };
      else if (winner === 'remote' && r) mergedContent[path] = { source: 'remote', digest: r };
      continue;
    }
    const winner = chooseSide(ctx, 'template-file', ['content', path]);
    recordConflict(ctx, 'template-file', ['content', path], path, {
      label: `${path} (edited on both Macs)`,
      localSummary: 'This Mac’s version',
      remoteSummary: 'Other Mac’s version',
      winner,
    });
    mergedContent[path] = winner === 'local' ? { source: 'local', digest: l } : { source: 'remote', digest: r };
  }

  // Owned referenced `texts/*`: 3-way file merge, dropping down to frontmatter + diff3 when both sides edited.
  for (const path of [...ownedTextPaths].sort()) {
    const b = base.content[path], l = local.content[path], r = remote.content[path];
    if (l && r && l === r) { mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (l === b && r) { mergedContent[path] = { source: 'remote', digest: r }; continue; }
    if (r === b && l) { mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (l && !r) { mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (r && !l) { mergedContent[path] = { source: 'remote', digest: r }; continue; }
    if (!l && !r) { if (b) mergedContent[path] = { source: 'base', digest: b }; continue; }
    // Both sides edited the same owned text differently: run Markdown 3-way merge when bodies were supplied.
    const supplied = texts[path];
    if (supplied) {
      const merged = mergeMarkdown(supplied.base ?? '', supplied.local, supplied.remote, defaultSide,
        (field, fallback) => chooseSide(ctx, 'text-content', ['content', path, ...(field ? [field] : [])], fallback ?? defaultSide));
      for (const issue of merged.conflicts) {
        const conflictPath = ['content', path, ...(issue.field ? [issue.field] : [])];
        const loc = issue.field ? `${path} (${issue.field})` : path;
        const label = issue.field ? conflictDetail(loc, issue.local, issue.remote, issue.winner) : `${path} (overlapping edits)`;
        recordConflict(ctx, 'text-content', conflictPath, loc, {
          label,
          localSummary: issue.field ? summarizeValue(issue.local, 'This Mac’s value') : 'This Mac’s edits',
          remoteSummary: issue.field ? summarizeValue(issue.remote, 'Other Mac’s value') : 'Other Mac’s edits',
          winner: issue.winner,
        });
      }
      mergedContent[path] = { source: 'merged', text: merged.text };
    } else {
      const winner = chooseSide(ctx, 'text-content', ['content', path]);
      recordConflict(ctx, 'text-content', ['content', path], path, {
        label: `${path} (edited on both Macs)`,
        localSummary: 'This Mac’s version',
        remoteSummary: 'Other Mac’s version',
        winner,
      });
      mergedContent[path] = winner === 'local' ? { source: 'local', digest: l! } : { source: 'remote', digest: r! };
    }
  }

  // Owned referenced `files/*` (GPX, JSON, etc.): whole-file 3-way merge, conflict if both sides changed differently.
  for (const path of [...ownedFilePaths].sort()) {
    const b = base.content[path], l = local.content[path], r = remote.content[path];
    if (l && r && l === r) { mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (l === b && r) { mergedContent[path] = { source: 'remote', digest: r }; continue; }
    if (r === b && l) { mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (l && !r) { mergedContent[path] = { source: 'local', digest: l }; continue; }
    if (r && !l) { mergedContent[path] = { source: 'remote', digest: r }; continue; }
    if (!l && !r) { if (b) mergedContent[path] = { source: 'base', digest: b }; continue; }
    const winner = chooseSide(ctx, 'file-content', ['content', path]);
    recordConflict(ctx, 'file-content', ['content', path], path, {
      label: `${path} (edited on both Macs)`,
      localSummary: 'This Mac’s version',
      remoteSummary: 'Other Mac’s version',
      winner,
    });
    mergedContent[path] = winner === 'local' ? { source: 'local', digest: l! } : { source: 'remote', digest: r! };
  }

  return { ok: true, project: finalProject, photos: finalPhotos, content: mergedContent, conflicts: ctx.conflicts };
}
