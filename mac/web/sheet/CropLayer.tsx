// The crop editor on the sheet: the shared CropEditor over the box of the selected photo, with what it needs of the
// book and the caption of its photo. The app draws its bar (editBar.ts) and the box's other settings, so the bar here
// is only where the caption field opens.
import { useRef } from 'react';
import { CropEditor } from '../../../src/CropEditor';
import { declaresCaptionBoxes, printsCaption } from '../../../src/CaptionField';
import type { Rect } from '../../../src/book-geometry';
import { photoPreviewUrl } from '../../../src/book-summary';
import type { SourceUsage } from '../../../src/editing';
import { printedCaption } from '../../../src/inline-caption';
import { attachedEditPaths } from '../../../src/inspector-model';
import { coverInstance } from '../../../src/project';
import { orientationKey, orientationOf, orientedSource } from '../../../src/spread';
import type { EditQueue } from './edits';
import type { Crop, ShownCrop } from './useCrop';
import { declarationOf } from './view';
import type { BoxAt, SheetView } from './view';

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

/** Whether the box prints its photo's caption, as far as the template says so (App.tsx, `captionPrinted`). */
export const captionPrinted = (view: SheetView, { spread, page, box }: BoxAt) =>
  view.geometry?.targets.some((target) => target.caption === box && target.spread === spread && target.page === page)
    || printsCaption(declaresCaptionBoxes(view.template), declarationOf(view, { spread, page, box }, true)?.parameters);

export function CropLayer({ view, crop, shown, queue, usage, host }: {
  view: SheetView; crop: Crop; shown: ShownCrop; queue: EditQueue; usage: SourceUsage; host: HTMLElement | null;
}) {
  const { open, summary, held, photo, frame, sheet, size, label } = shown;
  const { spread, page, box, layout } = open;
  const print = printOf(view, spread);
  const owned = view.geometry?.targets.find(({ owner, ...target }) => target.spread === spread && target.page === page && owner?.type === 'box' && owner.id === box);
  // The caption typing began over, which is the one the edit replaces: another may arrive while it is typed. One that
  // is still being saved is what the field shows.
  const before = useRef<string>(undefined);
  const captionNow = () => queue.captionUnderWay(photo) ?? printedCaption(summary, photo);
  return <div className="crop-layer" data-side={gutterSide(frame, sheet)}>
    <CropEditor key={spread + ':' + box + ':' + orientationKey(orientationOf(held))} box={box} label={label} frame={frame} photo={size}
      src={orientedSource(photoPreviewUrl(summary, photo), held)} placement={shown.placement} settling={!!open.leaving}
      inchesPerPixel={print && print.width / sheet.width / 25.4} resolution={print?.resolution}
      save={crop.save} close={crop.close} remove={crop.remove} turn={crop.turn}
      custom={!!frame.custom} preview={crop.setPreview} finishRef={crop.finishRef} toolbarHost={host}
      identity={{ spread, ...(page ? { page } : {}), box, attached: owned ? attachedEditPaths(owned.edits, { type: 'box', id: box }) : [] }}
      openCaption={summary.photoIndex[photo] && crop.askCaption}
      bar={{ summary, turn: crop.turn, caption: summary.photoIndex[photo] ? { photo, usage, request: open.caption, printed: captionPrinted(view, open),
        typing: () => { before.current = captionNow(); },
        save: (caption) => {
          const from = before.current ?? captionNow();
          before.current = undefined;
          void queue.run({ label: 'Caption updated', caption: { photo, caption, before: from, spread, ...(page ? { page } : {}), layout, box, ofPhoto: true } });
        } } : undefined }} />
  </div>;
}
