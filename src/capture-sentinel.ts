// A hidden window's capture can return an older compositor frame than the DOM it was asked for: after heavy GPU work,
// such as large WebGL maps, it has returned the book's own layout (its first spread) in place of the artwork that had
// replaced it, and a blank surface for a contact sheet. The artwork view therefore paints a small strip of colours
// chosen for each capture just below the artwork, in the same frame, and the capture includes it: pixels without that
// strip were not composited after the artwork was placed, so they are retried or rejected, never returned.

export type Rgb = readonly [number, number, number];
export type Sentinel = { first: Rgb; second: Rgb };

// Cells of the strip, left to right: first, second, first. Each is cellWidth × height CSS pixels.
export const sentinelStrip = { cellWidth: 8, height: 4, cells: 3 } as const;
export const sentinelWidth = sentinelStrip.cellWidth * sentinelStrip.cells;

export function parseSentinel(value: string | null): Sentinel | undefined {
  const match = value && /^([0-9a-f]{6})-([0-9a-f]{6})$/.exec(value);
  if (!match) return undefined;
  const rgb = (text: string): Rgb => [0, 2, 4].map((i) => parseInt(text.slice(i, i + 2), 16)) as unknown as Rgb;
  return { first: rgb(match[1]), second: rgb(match[2]) };
}
