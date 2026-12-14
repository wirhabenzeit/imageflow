import type { BookGeometry, Rect, SheetMetadata } from './desktop';

export type StageSheetRect = Rect & { spread: string; widthMm: number; heightMm: number };
export type RevisionedSheetMetadata = { revision: string; meta: SheetMetadata };

/**
 * Merges normalized per-sheet metadata for each sheet strictly matching the revision of its currently displayed
 * artwork (live sheet iframe or decoded canvas bitmap). Metadata from another revision — including a newer
 * `book-status` run whose replacement artwork has not arrived or decoded yet — is never paired with stale artwork.
 */
export function mergeSheetMetadata(
  displayedRevisions: ReadonlyMap<string, string>,
  status: { revision?: string; sheets: ReadonlyMap<string, SheetMetadata> },
  captures?: ReadonlyMap<string, RevisionedSheetMetadata>,
  live?: ReadonlyMap<string, RevisionedSheetMetadata>,
): Map<string, SheetMetadata> {
  const merged = new Map<string, SheetMetadata>();
  for (const [id, revision] of displayedRevisions) {
    const liveEntry = live?.get(id);
    if (liveEntry && liveEntry.revision === revision) {
      merged.set(id, liveEntry.meta);
      continue;
    }
    const captureEntry = captures?.get(id);
    if (captureEntry && captureEntry.revision === revision) {
      merged.set(id, captureEntry.meta);
      continue;
    }
    if (status.revision === revision) {
      const statusMeta = status.sheets.get(id);
      if (statusMeta) merged.set(id, statusMeta);
    }
  }
  return merged;
}

const pxPerMm = 96 / 25.4;

function restingOrigin(element: HTMLElement, ancestor: HTMLElement): { x: number; y: number } | undefined {
  let x = 0, y = 0;
  let current: HTMLElement | null = element;
  while (current && current !== ancestor) {
    x += current.offsetLeft;
    y += current.offsetTop;
    const parent = current.offsetParent as HTMLElement | null;
    if (!parent) return undefined;
    if (parent !== ancestor) {
      x += parent.clientLeft;
      y += parent.clientTop;
    }
    current = parent;
  }
  return current === ancestor ? { x, y } : undefined;
}

/**
 * Reads every laid-out `.canvas-sheet-frame` inside `stage` in `stage`-relative resting CSS pixels.
 * Walking `offsetParent` yields layout positions unaffected by Web Animations API reorder transforms;
 * `.stage` and its CSS Grid already apply `--canvas-zoom` and `--canvas-columns`.
 */
export function measureStageSheets(stage: HTMLElement | null, defaultWidthMm: number, defaultHeightMm: number,
  coverWidthMm?: number, coverHeightMm?: number): StageSheetRect[] {
  if (!stage) return [];
  let origin: DOMRect | undefined;
  const sheets: StageSheetRect[] = [];
  for (const node of stage.querySelectorAll<HTMLElement>('.canvas-sheet[data-canvas-spread]')) {
    const spread = node.dataset.canvasSpread;
    const frame = node.querySelector<HTMLElement>('.canvas-sheet-frame');
    if (!spread || !frame) continue;
    const resting = restingOrigin(frame, stage);
    let x: number, y: number, width: number, height: number;
    if (resting) {
      x = resting.x;
      y = resting.y;
      width = frame.offsetWidth;
      height = frame.offsetHeight;
    } else {
      origin ??= stage.getBoundingClientRect();
      const box = frame.getBoundingClientRect();
      x = box.x - origin.x;
      y = box.y - origin.y;
      width = box.width;
      height = box.height;
    }
    if (width <= 0 || height <= 0) continue;
    const isCover = spread === '.cover';
    sheets.push({
      spread,
      x,
      y,
      width,
      height,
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
