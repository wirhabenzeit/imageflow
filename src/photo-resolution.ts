import type { Dimensions, Placement } from './spread';

/**
 * What a render found of the resolution of the photos in its boxes (API-022): how many could be measured and which one
 * prints at the fewest pixels, so a check without findings says that the photos pass, not that nobody looked. A photo
 * drawn from a preview is measured by its original's size; one without a preview yet is not measured.
 */
export type PhotoResolution = { minimumPpi: number | null; measured: number; notMeasured: number;
  lowest?: { ppi: number; spread?: string; cover?: true; page?: 'left' | 'right'; box: string; source?: string } };

export const newResolution = (minimum: number | undefined): PhotoResolution => ({ minimumPpi: minimum ?? null, measured: 0, notMeasured: 0 });

/**
 * The photo in an inspected box (API-021, 26 Nov): its original's size in pixels and the ppi it prints at in the box.
 * `measured` is true where the render measured it (the box's `data-ppi`), as `PhotoResolution.measured` counts it, by
 * its original's size; false where the render has no size for the photo, such as one whose file is unavailable, and the
 * ppi is estimated from the size its source reported, the box's size and its crop, or null without a known size.
 * `placement` and `boxMm` (the box's own size, unrotated, as the measurement uses it) are what the estimate uses; the
 * render passes them, and the reply leaves them out.
 */
export type PhotoPrint = { widthPx?: number; heightPx?: number; ppi: number | null; measured: boolean; placement?: Placement;
  boxMm?: { width: number; height: number } };

/** What the render knows of a box's photo: measured where it has a size for it, else what an estimate needs. */
export function renderedPrint(ppi: string | undefined, photo: Dimensions | undefined, placement: Placement, boxMm: { width: number; height: number }): PhotoPrint {
  const value = ppi === undefined ? NaN : Number(ppi);
  return photo && Number.isFinite(value) ? { widthPx: photo.width, heightPx: photo.height, ppi: Math.round(value), measured: true }
    : { ppi: null, measured: false, placement, boxMm };
}

/** Counts a box that holds a photo. `ppi` is undefined where the photo is not drawn. */
export function countResolution(resolution: PhotoResolution, ppi: number | undefined, place: Omit<NonNullable<PhotoResolution['lowest']>, 'ppi'>) {
  if (ppi === undefined || !Number.isFinite(ppi)) { resolution.notMeasured++; return; }
  resolution.measured++;
  const rounded = Math.round(ppi);
  if (!resolution.lowest || rounded < resolution.lowest.ppi) resolution.lowest = { ppi: rounded, ...place };
}
