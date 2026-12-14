import type { Rect } from './desktop';
import type { ResolvedCover } from './cover';

/** The cover's guides over its sheet on the canvas: trim, safe areas, folds and fold avoidance, from the resolved cover. */
export function CoverGuides({ geometry, sheet: rect }: { geometry: ResolvedCover; sheet?: Rect }) {
  const { sheet, trim, folds, safe, avoid } = geometry;
  const position = (area: Rect) => ({
    left: (area.x - sheet.x) / sheet.width * 100 + '%',
    top: (area.y - sheet.y) / sheet.height * 100 + '%',
    width: area.width / sheet.width * 100 + '%',
    height: area.height / sheet.height * 100 + '%',
  });
  return <div className="cover-guides" aria-hidden="true" style={rect ? { left: rect.x, top: rect.y, width: rect.width, height: rect.height } : { inset: 0 }}>
    <div className="trim-guide" style={position(trim)} />
    {Object.entries(safe).map(([region, area]) => area && <div key={region} className="safe-guide" style={position(area)} />)}
    {folds.map((x) => <div key={x} className="gutter-guide" style={{ left: (x - sheet.x) / sheet.width * 100 + '%', height: '100%' }} />)}
    {avoid.map((area) => <div key={area.x} className="cover-fold-avoidance" style={position(area)} />)}
  </div>;
}
