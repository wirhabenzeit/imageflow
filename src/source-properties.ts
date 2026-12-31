
/**
 * Curation marks a source provider's library keeps for a photo (ADR 0014): stars, pick and reject flags and colour
 * labels of Lightroom Classic, favourites of Apple Photos. A provider records them as keys of an asset fact's `extra`, and
 * declares here which keys they are and what they mean, in a small vocabulary the host owns. The host draws, lists and
 * filters by them the same way for every provider. They are read-only, never reach a template and are no part of the
 * book-state revision. Pure module: no host APIs.
 *
 * The keys a spec reads (`rating`, `flag`, `color`, `colorLabel`, `favorite`) are reserved for that meaning; every
 * other key of `extra` stays the provider's own, which the host does not read.
 */
export const sourceColors = ['red', 'yellow', 'green', 'blue', 'purple'] as const;
export type SourceColor = typeof sourceColors[number];

export type SourceBadgeMark =
  | { kind: 'stars'; value: 1 | 2 | 3 | 4 | 5 }
  | { kind: 'heart' }
  | { kind: 'flag'; value: 'pick' | 'reject' }
  /** `label` is the library's own name for the colour where it differs from the colour's (a custom label set). */
  | { kind: 'color'; value: SourceColor; label?: string };

export type SourcePropertySpec = {
  /** Stable key used in PhotoView persistence, commands and filters, e.g. 'lightroom:rating'. */
  id: string;
  /** The mark this property reads. It decides the overlay, the Inspector row and the filter control. */
  kind: SourceBadgeMark['kind'];
  /** Label inside View → <Provider> → … */
  viewLabel: string;
  /** Overlay visibility while the user has not toggled this property. */
  defaultVisible: boolean;
  /** Label in the photo Inspector's facts list. */
  inspectorLabel: string;
  /** The mark in an asset fact's `extra`; undefined when unset or not a value of the vocabulary. */
  read(extra: Record<string, unknown> | undefined): SourceBadgeMark | undefined;
};

/** One provider's properties: its label heads the View submenu and the Filter section. */
export type SourceProviderProperties = { provider: string; label: string; properties: readonly SourcePropertySpec[] };

const isColor = (value: unknown): value is SourceColor => (sourceColors as readonly unknown[]).includes(value);

export const sourceProperties: readonly SourceProviderProperties[] = [
  { provider: 'lightroom', label: 'Lightroom Classic', properties: [
    { id: 'lightroom:rating', kind: 'stars', viewLabel: 'Show Stars', defaultVisible: true, inspectorLabel: 'Rating',
      read: (extra) => { const value = extra?.rating; return value === 1 || value === 2 || value === 3 || value === 4 || value === 5 ? { kind: 'stars', value } : undefined; } },
    { id: 'lightroom:flag', kind: 'flag', viewLabel: 'Show Flags', defaultVisible: true, inspectorLabel: 'Flag',
      read: (extra) => { const value = extra?.flag; return value === 'pick' || value === 'reject' ? { kind: 'flag', value } : undefined; } },
    { id: 'lightroom:color', kind: 'color', viewLabel: 'Show Color Labels', defaultVisible: false, inspectorLabel: 'Color label',
      read: (extra) => {
        const value = extra?.color, label = extra?.colorLabel;
        if (!isColor(value)) return undefined;
        return { kind: 'color', value, ...(typeof label === 'string' && label.trim() && label.trim().toLowerCase() !== value ? { label: label.trim() } : {}) };
      } },
  ] },
  { provider: 'photos', label: 'Apple Photos', properties: [
    { id: 'photos:favorite', kind: 'heart', viewLabel: 'Show Favorites', defaultVisible: true, inspectorLabel: 'Favorite',
      read: (extra) => extra?.favorite === true ? { kind: 'heart' } : undefined },
  ] },
];

export const propertySpec = (id: string) => sourceProperties.flatMap(({ properties }) => properties).find((spec) => spec.id === id);
