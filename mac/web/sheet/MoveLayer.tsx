// What is being dragged out of a box, at the pointer, and an outline around where it would land.
import type { ProjectSummary } from '../../../src/book-summary';
import { sourceTitle } from '../../../src/source-items';
import type { Move } from './useMove';

export function MoveLayer({ summary, moving: { kind, source, x, y, over } }: { summary: ProjectSummary; moving: NonNullable<Move['moving']> }) {
  return <>
    {over && <div className="box-highlight" aria-hidden="true" style={{ left: over.x, top: over.y, width: over.width, height: over.height }} />}
    {kind === 'text' ? <span className="text-move-ghost" style={{ left: x, top: y }}><span className="content-kind" aria-hidden="true">Aa</span>{sourceTitle(summary, 'text', source)}</span>
      : summary.photos[source] && <img className="photo-move-ghost" src={summary.photos[source]} alt="" style={{ left: x, top: y }} />}
  </>;
}
