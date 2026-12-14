import type { BookGeometry, Rect, SheetMetadata } from './desktop';

export type StageSheetRect = Rect & { spread: string; widthMm: number; heightMm: number };
export type RevisionedSheetMetadata = { revision: string; meta: SheetMetadata };

/**
 * Merges normalized per-sheet metadata from `book-status`, canvas WebP captures and the active live sheet iframe.
 * Current-revision entries always beat stale-revision entries, so a stale screenshot from before a layout change can
 * never override current `book-status` boxes on either selected or unselected spreads.
 */
export function mergeSheetMetadata(
  currentRevision: string | undefined,
  status: { revision?: string; sheets: ReadonlyMap<string, SheetMetadata> },
  captures?: ReadonlyMap<string, RevisionedSheetMetadata>,
  live?: ReadonlyMap<string, RevisionedSheetMetadata>,
): Map<string, SheetMetadata> {
  const merged = new Map<string, SheetMetadata>();
  const statusCurrent = !!currentRevision && status.revision === currentRevision;
  if (!statusCurrent) {
    // While the new revision is still loading, fall back to prior metadata so overlays stay steady.
    for (const [id, meta] of status.sheets) merged.set(id, meta);
    if (captures) for (const [id, entry] of captures) merged.set(id, entry.meta);
    if (live) for (const [id, entry] of live) merged.set(id, entry.meta);
  }
  if (statusCurrent) {
    for (const [id, meta] of status.sheets) merged.set(id, meta);
  }
  if (currentRevision && captures) {
    for (const [id, entry] of captures) {
      if (entry.revision === currentRevision) merged.set(id, entry.meta);
    }
  }
  if (currentRevision && live) {
    for (const [id, entry] of live) {
      if (entry.revision === currentRevision) merged.set(id, entry.meta);
    }
  }
  return merged;
}

const pxPerMm = 96 / 25.4;

/**
 * Reads every laid-out `.canvas-sheet-frame` inside `stage` in `stage`-relative CSS pixels.
 * Because `.stage` and its CSS Grid already apply `--canvas-zoom` and `--canvas-columns`,
 * the measured rectangles are exact at every resize, zoom level and grid mode with no scaling math.
 */
export function measureStageSheets(stage: HTMLElement | null, defaultWidthMm: number, defaultHeightMm: number,
  coverWidthMm?: number, coverHeightMm?: number): StageSheetRect[] {
  if (!stage) return [];
  const origin = stage.getBoundingClientRect();
  const sheets: StageSheetRect[] = [];
  for (const node of stage.querySelectorAll<HTMLElement>('.canvas-sheet[data-canvas-spread]')) {
    const spread = node.dataset.canvasSpread;
    const frame = node.querySelector<HTMLElement>('.canvas-sheet-frame');
    if (!spread || !frame) continue;
    const box = frame.getBoundingClientRect();
    if (box.width <= 0 || box.height <= 0) continue;
    const isCover = spread === '.cover';
    sheets.push({
      spread,
      x: box.x - origin.x,
      y: box.y - origin.y,
      width: box.width,
      height: box.height,
      widthMm: isCover && coverWidthMm ? coverWidthMm : defaultWidthMm,
      heightMm: isCover && coverHeightMm ? coverHeightMm : defaultHeightMm,
    });
  }
  return sheets;
}

/**
 * Projects sheet-relative normalized (0..1) `SheetMetadata` onto live stage sheet rectangles to produce the
 * `BookGeometry` shape consumed by canvas hit testing, hover, view anchoring and floating editors.
 */
export function projectStageGeometry(
  stageWidth: number,
  stageHeight: number,
  stageSheets: readonly StageSheetRect[],
  metadata: ReadonlyMap<string, SheetMetadata>,
  columns: number,
): BookGeometry | undefined {
  if (!stageSheets.length) return undefined;
  const project = <T extends Rect>(sheet: StageSheetRect, item: T): T => ({
    ...item,
    x: sheet.x + item.x * sheet.width,
    y: sheet.y + item.y * sheet.height,
    width: item.width * sheet.width,
    height: item.height * sheet.height,
  });
  const sheets: BookGeometry['sheets'] = [];
  const boxes: BookGeometry['boxes'] = [];
  const targets: BookGeometry['targets'] = [];
  const setTargets: NonNullable<BookGeometry['setTargets']> = [];
  for (const sheet of stageSheets) {
    const meta = metadata.get(sheet.spread);
    const widthMm = meta?.widthMm || sheet.widthMm;
    const zoom = widthMm > 0 ? sheet.width / (widthMm * pxPerMm) : 1;
    sheets.push({ spread: sheet.spread, x: sheet.x, y: sheet.y, width: sheet.width, height: sheet.height, zoom });
    if (!meta) continue;
    for (const box of meta.boxes) boxes.push(project(sheet, box));
    for (const target of meta.targets) targets.push(project(sheet, target));
    if (meta.setTargets) for (const target of meta.setTargets) setTargets.push(project(sheet, target));
  }
  return {
    type: 'geometry',
    width: Math.ceil(stageWidth),
    height: Math.ceil(stageHeight),
    ...(columns ? { columns } : {}),
    fitWidth: Math.ceil(stageWidth),
    sheets,
    boxes,
    targets,
    ...(setTargets.length ? { setTargets } : {}),
  };
}
