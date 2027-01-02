// The crop editor on the sheet: the shared CropEditor over the box of the selected photo, with what it needs of the
// book. The app draws its bar (editBar.ts) and has the box's other settings and the photo's caption.
import { CropEditor } from '../../../src/CropEditor';
import type { Rect } from '../../../src/book-geometry';
import { photoPreviewUrl } from '../../../src/book-summary';
import { attachedEditPaths } from '../../../src/inspector-model';
import { coverInstance } from '../../../src/project';
import { orientationKey, orientationOf, orientedSource } from '../../../src/spread';
import type { Crop, ShownCrop } from './useCrop';
import type { SheetView } from './view';

/** The half of the sheet that the faded photo around its box stays on: a photo of one page does not reach across the
 * gutter. One as wide as its page, or on both, is not held back. */
export function gutterSide(frame: Rect, sheet: Rect): 'left' | 'right' | undefined {
  const middle = sheet.x + sheet.width / 2;
  if (frame.width >= sheet.width / 2 - 2) return undefined;
  return frame.x + frame.width <= middle + 2 ? 'left' : frame.x >= middle - 2 ? 'right' : undefined;
}

/** The sheet as it is printed, which says how sharp the cropped photo prints. */
function printOf({ facts, template }: SheetView, spread: string) {
  if (spread !== coverInstance) return facts.format && template && { width: facts.format.spreadWidth, resolution: template.format.output.resolution };
  const cover = facts.coverGeometry?.geometry;
  return cover && { width: cover.sheet.width, resolution: cover.output.resolution };
}

export function CropLayer({ view, crop, shown }: {
  view: SheetView; crop: Crop; shown: ShownCrop;
}) {
  const { open, summary, held, photo, frame, sheet, size, label } = shown;
  const { spread, page, box } = open;
  const print = printOf(view, spread);
  const owned = view.geometry?.targets.find(({ owner, ...target }) => target.spread === spread && target.page === page && owner?.type === 'box' && owner.id === box);
  return <div className="crop-layer" data-side={gutterSide(frame, sheet)}>
    <CropEditor key={spread + ':' + box + ':' + orientationKey(orientationOf(held))} label={label} frame={frame} photo={size}
      src={orientedSource(photoPreviewUrl(summary, photo), held)} placement={shown.placement} settling={!!open.leaving}
      inchesPerPixel={print && print.width / sheet.width / 25.4} resolution={print?.resolution}
      save={crop.save} close={crop.close} remove={crop.remove} turn={crop.turn}
      custom={!!frame.custom} preview={crop.setPreview} finishRef={crop.finishRef}
      identity={{ spread, ...(page ? { page } : {}), box, attached: owned ? attachedEditPaths(owned.edits, { type: 'box', id: box }) : [] }} />
  </div>;
}
