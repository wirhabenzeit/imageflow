import { deriveTips } from '../src/sync-snapshot';
import type { CommitHeader } from '../src/sync-snapshot';

/** What the viewer keeps of a book in localStorage between visits: the zone's change token and commit headers. */
export type BookCache = { token: string; names: string[]; headers: Record<string, CommitHeader> };

export type ZoneFeed = { changed: string[]; deleted: string[]; token?: string };

/**
 * Merges a CloudKit zone change feed into the cached book state.
 *
 * Advances the stored change token only when every commit reported in `feed.changed` was fetched without a transient
 * error (`complete === true`). If any commit was missing from the fetch or threw while reading, the previous token is
 * preserved so the next refresh retries those records instead of permanently skipping them. Schema mismatches from a
 * newer ImageFlow are logged by the caller with `complete === true` so the token does not stall forever.
 */
export function mergeBookCache(
  previous: BookCache | undefined,
  feed: ZoneFeed,
  parsedCommits: ReadonlyMap<string, CommitHeader>,
  complete: boolean,
): { cache?: BookCache; records: number; tips: CommitHeader[] } {
  const headers: Record<string, CommitHeader> = { ...previous?.headers };
  for (const name of feed.deleted) delete headers[name];
  for (const [name, header] of parsedCommits) headers[name] = header;
  const names = new Set(previous?.names);
  for (const name of feed.changed) names.add(name);
  for (const name of feed.deleted) names.delete(name);
  const nextToken = complete ? feed.token : previous?.token;
  const cache = nextToken
    ? { token: nextToken, names: complete ? [...names] : [...(previous?.names ?? [])], headers }
    : undefined;
  return { cache, records: names.size, tips: deriveTips(Object.values(headers)) };
}
