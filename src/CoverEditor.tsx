import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { DragEvent } from 'react';
import { BookFrame } from './BookFrame';
import { PhotoContent } from './BoxContent';
import type { SourceUsage } from './editing';
import { Fields } from './Fields';
import { revealIn } from './reveal';
import type { CoverBoxRect, CoverLayoutInfo, ProjectSummary, Rect, RenderStatus } from './desktop';
import { photoMime, photosMime } from './source-items';
import type { CoverResolution, ResolvedCover } from './cover';
import type { CoverState } from './project';

type ActiveCover = Exclude<CoverResolution, { status: 'unavailable' }>;
type CoverStatus = { project: string; status: RenderStatus };
const dimension = (mm: number) => Number(mm.toFixed(2));

function CoverGuides({ geometry }: { geometry: ResolvedCover }) {
  const { sheet, trim, folds, safe, avoid } = geometry;
  const position = (rect: Rect) => ({
    left: (rect.x - sheet.x) / sheet.width * 100 + '%',
    top: (rect.y - sheet.y) / sheet.height * 100 + '%',
    width: rect.width / sheet.width * 100 + '%',
    height: rect.height / sheet.height * 100 + '%',
  });
  return <div className="cover-guides" aria-hidden="true">
    <div className="trim-guide" style={position(trim)} />
    {Object.entries(safe).map(([region, rect]) => rect && <div key={region} className="safe-guide" style={position(rect)} />)}
    {folds.map((x) => <div key={x} className="gutter-guide" style={{ left: (x - sheet.x) / sheet.width * 100 + '%', height: '100%' }} />)}
    {avoid.map((rect) => <div key={rect.x} className="cover-fold-avoidance" style={position(rect)} />)}
  </div>;
}

/** The photo box under a point of the sheet, in mm from its top left; the last drawn wins, as on the page canvas. */
export function coverBoxAt(boxes: readonly CoverBoxRect[], x: number, y: number) {
  return boxes.findLast((box) => x >= box.x && x <= box.x + box.width && y >= box.y && y <= box.y + box.height);
}

export function CoverCanvas({ project, geometry: cover, definition, guides, toggleGuides, openInspector, onStatus, place }: {
  project: string; geometry: ActiveCover; definition?: CoverLayoutInfo; guides: boolean;
  toggleGuides: () => void; openInspector: () => void; onStatus: (status: CoverStatus) => void;
  /** Places a photo dragged from the sidebar in a cover box; absent while the book can't change. */
  place?: (box: string, photo: string) => void;
}) {
  const surface = useRef<HTMLDivElement>(null);
  const [result, setResult] = useState<CoverStatus>();
  const [displayed, setDisplayed] = useState<ActiveCover>();
  const [width, setWidth] = useState(0);
  const [boxes, setBoxes] = useState<{ project: string; boxes: CoverBoxRect[] }>();
  const [dropBox, setDropBox] = useState<string>();
  const visible = displayed ?? cover;
  const { sheet } = visible.geometry;
  useLayoutEffect(() => {
    const element = surface.current;
    if (!element) return;
    const fit = () => setWidth(Math.max(0, Math.min(element.clientWidth, element.clientHeight * sheet.width / sheet.height)));
    fit();
    const observer = new ResizeObserver(fit);
    observer.observe(element);
    return () => observer.disconnect();
  }, [sheet.width, sheet.height]);
  function receive(status: RenderStatus, project: string) {
    if (status.state === 'ready' && status.cover) setDisplayed(status.cover);
    if (status.state === 'ready') setBoxes({ project, boxes: status.coverBoxes ?? [] });
    const next = { project, status };
    setResult(next);
    onStatus(next);
  }
  const status = result?.project === project ? result.status : undefined;
  const drawn = boxes?.project === project && definition ? boxes.boxes.filter(({ id }) => Object.hasOwn(definition.boxes, id)) : [];
  const photoDrag = (event: DragEvent) => event.dataTransfer.types.includes(photoMime) || event.dataTransfer.types.includes(photosMime);
  const boxUnder = (event: DragEvent) => {
    const bounds = event.currentTarget.getBoundingClientRect();
    if (!bounds.width) return;
    const scale = sheet.width / bounds.width;
    return coverBoxAt(drawn, (event.clientX - bounds.left) * scale, (event.clientY - bounds.top) * scale);
  };
  const highlighted = dropBox ? drawn.find(({ id }) => id === dropBox) : undefined;
  return <main className="cover-canvas" aria-label="Cover preview">
    <div className="cover-preview-bar">
      <span>{dimension(sheet.width)} × {dimension(sheet.height)} mm <span className="muted">· {visible.interiorPages} content pages</span></span>
      <button type="button" aria-pressed={guides} onClick={toggleGuides}>Guides</button>
    </div>
    {visible.status === 'provisional' && <p className="cover-notice" role="status">
      Draft size based on {visible.previewPages} pages. Adjust the content page count before exporting.
    </p>}
    <div ref={surface} className="cover-preview-surface">
      <div className="cover-preview-sheet" style={{ width, aspectRatio: sheet.width / sheet.height }}
        data-width-mm={dimension(sheet.width)} data-height-mm={dimension(sheet.height)} data-ready={status?.state === 'ready' || undefined}
        onDragOver={(event) => {
          if (!place || !photoDrag(event)) return;
          const box = boxUnder(event);
          setDropBox(box?.id);
          if (!box) return;
          event.preventDefault();
          event.dataTransfer.dropEffect = 'copy';
        }} onDragLeave={(event) => { if (!event.currentTarget.contains(event.relatedTarget as Node | null)) setDropBox(undefined); }}
        onDrop={(event) => {
          setDropBox(undefined);
          const box = place && photoDrag(event) ? boxUnder(event) : undefined;
          if (!box) return;
          event.preventDefault();
          let photo = event.dataTransfer.getData(photoMime);
          if (!photo) {
            // Several photos dragged at once: a box holds one, the first.
            try { const ids: unknown = JSON.parse(event.dataTransfer.getData(photosMime)); if (Array.isArray(ids) && typeof ids[0] === 'string') photo = ids[0]; } catch { /* not a photo list */ }
          }
          if (photo) place!(box.id, photo);
        }}>
        <BookFrame project={project} view="cover" title="Exterior cover artwork" onStatus={receive} />
        {guides && <CoverGuides geometry={visible.geometry} />}
        {highlighted && <div className="box-highlight cover-drop-target" aria-hidden="true" style={{
          left: highlighted.x / sheet.width * 100 + '%', top: highlighted.y / sheet.height * 100 + '%',
          width: highlighted.width / sheet.width * 100 + '%', height: highlighted.height / sheet.height * 100 + '%' }} />}
        {status?.state === 'error'
          ? <p className="cover-preview-message" role="alert">{status.message}</p>
          : !definition ? <button type="button" className="cover-preview-message" onClick={openInspector}>Choose a cover layout</button> : null}
      </div>
    </div>
  </main>;
}

export function CoverInspector({ summary, cover, layouts, writable, choose, change, focus, caption }: {
  /** The box or element to point out, as a Book check finding asks for. */
  focus?: { box: string; at: number }; summary: ProjectSummary; cover?: CoverState; layouts: Record<string, CoverLayoutInfo>; writable: boolean;
  caption?: { usage: SourceUsage; save: (box: string, photo: string, caption: string) => void; printed?: (box: string) => boolean | undefined };
  choose: (layout: string) => void; change: (apply: (cover: CoverState) => void, label?: string) => void;
}) {
  const definition = cover && Object.hasOwn(layouts, cover.definition) ? layouts[cover.definition] : undefined;
  const panel = useRef<HTMLElement>(null);
  const [flash, setFlash] = useState<string>();
  useEffect(() => {
    const item = focus && panel.current?.querySelector<HTMLDetailsElement>('[data-cover-item="' + CSS.escape(focus.box) + '"]');
    if (!item) return;
    item.open = true;
    revealIn(panel.current!, item, true);
    setFlash(focus.box);
    const timer = setTimeout(() => setFlash(undefined), 900);
    return () => clearTimeout(timer);
  }, [focus]);
  return <aside ref={panel} className="inspector cover-inspector" aria-label="Cover inspector">
    <fieldset disabled={!writable}>
      <label className="field">Cover layout
        <select aria-label="Cover layout" value={definition && cover ? cover.definition : ''} onChange={(event) => choose(event.target.value)}>
          <option value="" disabled>Choose a layout…</option>
          {Object.entries(layouts).map(([id, layout]) => <option key={id} value={id}>{layout.label}</option>)}
        </select>
      </label>
      {definition && cover && <>
        <Fields schema={definition.parameters} values={cover.params} controls={definition.controls}
          update={(id, value) => change((state) => { state.params[id] = value; }, 'Cover text and settings changed')} />
        {Object.entries(definition.boxes).map(([id, box]) => <details key={id} open data-cover-item={id} className={flash === id ? 'flash' : undefined}>
          <summary>{box.label}</summary>
          <PhotoContent summary={summary} spread={cover} box={id} label={box.label} values change={change}
            caption={caption && { usage: caption.usage, printed: caption.printed?.(id), always: true, save: (photo, text) => caption.save(id, photo, text) }} />
          <Fields schema={box.parameters} controls={box.controls} values={cover.boxes[id]?.params ?? {}}
            update={(key, value) => change((state) => { (state.boxes[id] ??= { params: {} }).params[key] = value; }, 'Cover photo settings changed')} />
        </details>)}
        {Object.entries(definition.elements).map(([id, element]) => <details key={id} data-cover-item={id} className={flash === id ? 'flash' : undefined}>
          <summary>{element.label}</summary>
          <Fields schema={element.parameters} controls={element.controls} values={cover.elements[id]?.params ?? {}}
            update={(key, value) => change((state) => { (state.elements[id] ??= { params: {} }).params[key] = value; }, 'Cover element changed')} />
        </details>)}
      </>}
    </fieldset>
  </aside>;
}
