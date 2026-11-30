// Plain-text search for the editors' Find: where a query occurs in a text, as offsets into it.

export type TextMatch = { start: number; end: number };

/** More matches than this are not listed: the find bar says "1000+" and steps through the first ones. */
export const matchLimit = 1000;

/**
 * The occurrences of `query` in `text`, in order and not overlapping. Ignoring case uses Unicode case folding on the
 * text as it is, so the offsets stay those of `text` even where lowercasing would change a string's length (ß, İ).
 */
export function findMatches(text: string, query: string, { caseSensitive = false } = {}): { matches: TextMatch[]; capped: boolean } {
  const matches: TextMatch[] = [];
  if (!query) return { matches, capped: false };
  const pattern = new RegExp(query.replace(/[\\^$.*+?()[\]{}|/]/g, '\\$&'), caseSensitive ? 'gu' : 'giu');
  for (const match of text.matchAll(pattern)) {
    if (matches.length === matchLimit) return { matches, capped: true };
    matches.push({ start: match.index, end: match.index + match[0].length });
  }
  return { matches, capped: false };
}

/**
 * The match to go to from offset `from`, wrapping around the text: forward, the first starting at or after it; backward,
 * the last starting before it. -1 when there are none.
 */
export function matchFrom(matches: readonly TextMatch[], from: number, direction: 1 | -1) {
  if (!matches.length) return -1;
  if (direction === 1) {
    const index = matches.findIndex(({ start }) => start >= from);
    return index < 0 ? 0 : index;
  }
  const index = matches.findLastIndex(({ start }) => start < from);
  return index < 0 ? matches.length - 1 : index;
}
