import type { ResolvedCover } from '../../../src/cover';
import { sheetPages } from '../../../src/format';
import type { ResolvedFormat } from '../../../src/format';

/**
 * The canvas guides of a sheet as parts of it, for the native app, which draws them over its own canvas: what `Guides`
 * of App.tsx and `CoverGuides.tsx` draw. A fold is a line: it has no width.
 */
export type CanvasGuide = { kind: 'trim' | 'safe' | 'fold' | 'avoid'; x: number; y: number; width: number; height: number };

export function spreadGuides(format: ResolvedFormat): CanvasGuide[] {
  const { trim, bleed, safe, spreadWidth, height } = format;
  const pages = sheetPages(format);
  return [
    { kind: 'trim', x: pages[0].trimX / spreadWidth, y: bleed.top / height, width: trim.width * pages.length / spreadWidth, height: trim.height / height },
    ...(pages.length > 1 ? [{ kind: 'fold' as const, x: 0.5, y: 0, width: 0, height: 1 }] : []),
    ...pages.map(({ trimX, safeLeft, safeRight }) => ({ kind: 'safe' as const, x: (trimX + safeLeft) / spreadWidth, y: (bleed.top + safe.top) / height,
      width: (trim.width - safeLeft - safeRight) / spreadWidth, height: (trim.height - safe.top - safe.bottom) / height })),
  ];
}

export function coverGuides({ sheet, trim, folds, safe, avoid }: ResolvedCover): CanvasGuide[] {
  const part = (kind: CanvasGuide['kind'], area: { x: number; y: number; width: number; height: number }) => ({ kind,
    x: (area.x - sheet.x) / sheet.width, y: (area.y - sheet.y) / sheet.height, width: area.width / sheet.width, height: area.height / sheet.height });
  return [
    part('trim', trim),
    ...Object.values(safe).flatMap((area) => area ? [part('safe', area)] : []),
    ...folds.map((x) => part('fold', { x, y: sheet.y, width: 0, height: sheet.height })),
    ...avoid.map((area) => part('avoid', area)),
  ];
}
