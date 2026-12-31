import type { SourcePropertySpec } from './source-properties';

// `showSource`: a mark on each asset for where it comes from (in the book, linked, Lightroom Classic); on unless turned off.
// `sourceProps`: which marks of a provider's library show on the thumbnails (ADR 0014), by spec ID; a property not in
// it shows as its spec's `defaultVisible` says, so a view saved before a property existed takes the property's default.
export type PhotoView = { sort: 'capture' | 'name' | 'import'; group: 'none' | 'day' | 'gap'; gapMinutes: number; showTime: boolean; showSource: boolean;
  /** The order of the Texts list: by file name, or as imported. */
  textSort: 'name' | 'import'; sourceProps?: Record<string, boolean> };
/** Whether the thumbnails show a property's marks: as the user toggled it, or else as its spec says. */
export const showsProperty = (view: Pick<PhotoView, 'sourceProps'> | undefined, spec: SourcePropertySpec) => view?.sourceProps?.[spec.id] ?? spec.defaultVisible;
