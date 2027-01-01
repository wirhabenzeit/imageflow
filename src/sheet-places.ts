import type { SheetMetadata } from './book-geometry';
import type { PageEvents } from './page-protocol';

/** Where a drop on a sheet can land, as the native app is told: `locate` of App.tsx without a page. */
export function sheetPlaces({ spread, boxes, setTargets = [] }: SheetMetadata): PageEvents['places'] {
  const at = ({ page, x, y, width, height }: { page?: 'left' | 'right'; x: number; y: number; width: number; height: number }) => ({ ...(page ? { page } : {}), x, y, width, height });
  return { spread, places: [
    ...boxes.flatMap((box) => box.type === 'photo' || box.type === 'markdown' ? [{ kind: box.type, id: box.id, ...at(box) }] : []),
    ...setTargets.map((target) => ({ kind: 'set' as const, id: target.set, ...at(target) })),
  ] };
}
