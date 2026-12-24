import { fieldIsOn, settingsOnPage, writeFieldIn } from './inspector-model';
import { usePanelModel } from './panel-model';
import type { InspectorTarget } from './inspector-targets';
import { plainFormatted } from './formatted-text';
import { assetMenuState } from './asset-menu';
import { sourceFileName } from './source-locations';
import type { KeyboardEvent, ReactNode } from 'react';
import { useEffect, useMemo, useRef, useState } from 'react';
import { ModelFields } from './Fields';
import { resolveParams, sameValue } from './parameters';
import { PanelSection } from './PanelSection';
import { Icon } from './Icon';
import type { BookGeometry, EditOperations, ProjectSummary, RenderStatus, TemplateInfo } from './desktop';
import { layoutPreviewKey } from './layout-preview';
import { ArtworkPreview } from './ArtworkPreview';
import { revealIn } from './reveal';
import type { PageSide, ProjectFiles, SpreadState } from './project';
import { coverInstance, scopeSpread, sheetIn } from './project';
import { hasFacingPages, resolveFormat, spanRequiredAt } from './format';
import { keepSets, keptItems, layoutMime, locationLabel, shownContentTargets } from './page-editor';
import { keptEdit } from './kept-edit';
import { boxDeclaration, setItemKeys, takePhotoOut } from './photo-sets';
import type { ContentTarget, KeptItem } from './page-editor';
import { boxLabel, describeLayoutChange, editorLayoutChoices, editorLayoutPreviews, editorLayoutTarget, keptElements, pickerFamily, planLayoutChange, switchLayout } from './layouts';
import { keptMime, photoMime, sourceTitle, textMime } from './source-items';
import { readEdit, resolveEditPath } from './editing';
import type { SourceUsage } from './editing';
import { SourceInspector } from './SourceInspector';
import type { SourceRef } from './source-items';

export type Edit = (files: ProjectFiles) => void;

// Shows the spread in each layout it can switch to, as artwork captured from the template. A family is one preview, named
// after the family; its controls appear with the selected spread's parameters below the complete layout browser.
function LayoutPicker({ summary, spread, template, page, choose, hold, compact, coverRatio }: {
  summary: ProjectSummary; spread: SpreadState; template: TemplateInfo; page?: PageSide; coverRatio?: number; choose: (definition?: string) => void; hold?: boolean; compact?: boolean;
}) {
  const index = summary.project.spreads.findIndex(({ id }) => id === spread.id), count = summary.project.spreads.length;
  // The choices, and what each would change, depend only on the sheet, its page and position: the Inspector
  // re-renders far more often (hover, focus, usage), and each description plans a whole layout change.
  const { choices, allowed, consequence } = useMemo(() => {
    // The cover has no place among the pages: each of its layouts fits, and switching keeps its content by ID.
    if (spread.id === coverInstance) {
      const all = Object.keys(template.spreads);
      return { choices: all, allowed: new Set(all), consequence: () => '' };
    }
    const position = { index, count };
    const previews = editorLayoutPreviews(template.spreads, spread, template.layoutFamilies ?? {}, template.format, position, page, true);
    const blank = hasFacingPages(template.format) && spanRequiredAt(index, count, template.format) === 'spread';
    const ordered = [...previews].sort((a, b) => Number(template.spreads[b].span === 'spread') - Number(template.spreads[a].span === 'spread'));
    const described = new Map<string | undefined, string>();
    const consequence = (id?: string) => {
      if (!described.has(id)) {
        let text = '';
        try { text = describeLayoutChange(planLayoutChange(spread, editorLayoutTarget(template.spreads, id, template.format, position, page), template.spreads)); }
        catch { /* A choice the planner refuses has nothing to describe. */ }
        described.set(id, text);
      }
      return described.get(id)!;
    };
    return { choices: [...ordered, ...(blank ? ['__blank__'] : [])],
      allowed: new Set(editorLayoutChoices(template.spreads, spread, template.format, position, page)), consequence };
  }, [template, spread, page, index, count]);
  const current = spread.split ? scopeSpread(spread, page ?? 'left')?.definition : spread.definition;
  return <LayoutGrid summary={summary} spread={spread} template={template} page={page} hold={hold} compact={compact} coverRatio={coverRatio}
    choices={choices} allowed={allowed} current={current} choose={choose} consequence={consequence} />;
}

// A small working set of recently captured batches, so selecting another spread and coming back, or showing the same
// spread expanded and compact, reuses its pictures. A batch belongs to one book, template and set of network
// permissions; the preview key also holds the spread, its page and the content the previews read.
type DecodedArtwork = { id: string; src: string }[];
type DecodedLayoutBatch = { artwork: DecodedArtwork; targets: BookGeometry['targets'] };
const recentLayoutBatches = 4;
const layoutBatchCache = new Map<string, { scope: string; choices: string[]; batch: DecodedLayoutBatch }>();

function cachedLayoutBatch(key: string, scope: string, choices: string[]) {
  const entry = layoutBatchCache.get(key);
  if (!entry || entry.scope !== scope || entry.choices.length !== choices.length) return undefined;
  return entry.choices.every((id, index) => id === choices[index]) ? entry.batch : undefined;
}

function rememberLayoutBatch(key: string, scope: string, choices: string[], batch: DecodedLayoutBatch) {
  const replaced = layoutBatchCache.get(key);
  layoutBatchCache.delete(key);
  layoutBatchCache.set(key, { scope, choices: [...choices], batch });
  const evicted: DecodedLayoutBatch[] = replaced && replaced.batch !== batch ? [replaced.batch] : [];
  for (const oldest of layoutBatchCache.keys()) {
    if (layoutBatchCache.size <= recentLayoutBatches) break;
    const entry = layoutBatchCache.get(oldest);
    layoutBatchCache.delete(oldest);
    if (entry) evicted.push(entry.batch);
  }
  if (evicted.length) {
    // Defer revocation so any image briefly held in component state finishes transitioning before its URL is freed.
    setTimeout(() => {
      const live = new Set([...layoutBatchCache.values()].flatMap(entry => entry.batch.artwork.map(({ src }) => src)));
      for (const batch of evicted) for (const { src } of batch.artwork) if (!live.has(src)) URL.revokeObjectURL(src);
    }, 1000);
  }
}

function LayoutGrid({ summary, spread, template, page, choices, allowed, current, choose, consequence, hold, compact, coverRatio }: {
  summary: ProjectSummary; spread: SpreadState; template: TemplateInfo; page?: PageSide; hold?: boolean; compact?: boolean; coverRatio?: number;
  choices: string[]; allowed: ReadonlySet<string>; current?: string; choose: (definition?: string) => void; consequence: (id?: string) => string;
}) {
  const key = layoutPreviewKey(summary, template, spread) + ':' + (page ?? '');
  // The key identifies the exact page. Within a book, keep matching tiles painted across
  // page changes while the new batch decodes. Cover and interior art must stay separate.
  const scope = JSON.stringify([summary.handle ?? summary.folder, summary.templateHash ?? summary.id, summary.network ?? [], spread.id === coverInstance]);
  function recordSettings(ids: string[], targets: BookGeometry['targets']) {
    for (const id of ids) {
      if (Object.hasOwn(template.spreads, id)) editedOnPage.set(layoutKey(summary.templateHash, id),
        [...settingsOnPage(targets.filter(target => target.spread === id), template.spreads[id])]);
    }
  }
  // `cachedLayoutBatch` is keyed by `key` (excluding the session ID), so unrelated saves elsewhere in the book
  // reuse cached artwork without re-capturing. `summary.id` stays in the effect deps so an in-flight capture whose
  // session was replaced retries against the new session.
  const cached = cachedLayoutBatch(key, scope, choices);
  const [capture, setCapture] = useState<{ key: string; scope: string; artwork?: DecodedArtwork }>();
  const [retry, setRetry] = useState(0);
  const active = capture?.key === key && capture.scope === scope;
  const pending = !active && !cached;
  const failed = active && !capture.artwork && !cached;
  const artwork = cached?.artwork ?? (capture?.scope === scope ? capture.artwork : undefined);
  useEffect(() => {
    if (cached) {
      recordSettings(choices, cached.targets);
      if (!active) setCapture({ key, scope, artwork: cached.artwork });
      return;
    }
    if (hold || !pending) return;
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    async function load(retryDecode = true) {
      const result = await window.imageflow?.layoutArtwork(summary.id, spread.id, page).catch(() => null);
      if (cancelled) return;
      if (result && 'stale' in result) {
        // Stale revision or superseded by another capture: stay pending instead of marking failed.
        timer = setTimeout(() => { if (!cancelled) setRetry(n => n + 1); }, 60);
        return;
      }
      if (!result || result.artwork.length !== choices.length || result.artwork.some((entry, i) => entry.id !== choices[i])) {
        setCapture({ key, scope });
        return;
      }
      const decodedArtwork: DecodedArtwork = result.artwork.map(({ id, bytes, mimeType }) => ({
        id, src: URL.createObjectURL(new Blob([bytes as Uint8Array<ArrayBuffer>], { type: mimeType })),
      }));
      const decoded = await Promise.all(decodedArtwork.map(({ src }) => {
        const image = new Image();
        image.src = src;
        return image.decode().then(() => true, () => false);
      }));
      if (cancelled || !decoded.every(Boolean)) {
        for (const { src } of decodedArtwork) URL.revokeObjectURL(src);
        if (cancelled) return;
        // Keep the last good tiles painted for one fresh capture, then fall back to labels.
        if (retryDecode) timer = setTimeout(() => void load(false), 60);
        else setCapture({ key, scope });
        return;
      }
      const decodedBatch: DecodedLayoutBatch = { artwork: decodedArtwork, targets: result.targets };
      rememberLayoutBatch(key, scope, choices, decodedBatch);
      recordSettings(choices, result.targets);
      setCapture({ key, scope, artwork: decodedArtwork });
    }
    void load();
    return () => { cancelled = true; clearTimeout(timer); };
  }, [key, scope, hold, summary.id, spread.id, page, pending, cached, retry]);
  const format = resolveFormat(template.format);
  const families = template.layoutFamilies ?? {};
  const familyOf = (id: string) => pickerFamily(template.spreads, id, families);
  const name = (id: string) => id === '__blank__' ? 'Blank page' : familyOf(id) ? families[familyOf(id)!].label : template.spreads[id].label;
  // A family with a picker has one tile, shown in its current variant. Until the previews of a new variant arrive,
  // the tile still shows the previous one: it is the same tile, so it stays selected and enabled.
  const tile = (id: string) => familyOf(id) !== undefined ? 'family:' + familyOf(id) : id;
  const pictures = new Map<string, string>();
  for (const { id, src } of artwork ?? []) {
    pictures.set(id, src);
    if (tile(id) !== id) pictures.set(tile(id), src);
  }
  const picture = (id: string) => pictures.get(id) ?? pictures.get(tile(id));
  // The artwork grid reserves each picture's area from the format, even while the first capture is pending.
  return <div className={failed ? 'layout-picker' : 'layout-picker artwork-grid'} role="radiogroup" aria-label="Layout" data-revision={pending ? undefined : summary.id} data-spread={spread.id}
    aria-busy={pending || undefined}>
    {choices.map((id) => {
      const blank = id === '__blank__';
      const item = blank ? undefined : template.spreads[id];
      const family = blank ? undefined : familyOf(id);
      const checked = blank ? !!spread.split && !current : (id === current || (family !== undefined && current !== undefined && family === familyOf(current))) &&
        (item?.span === 'page' || !spread.split);
      const unavailable = !blank && !allowed.has(id);
      const description = unavailable ? 'Available on the ' + item?.sides?.join(' or ') + ' page' : consequence(blank ? undefined : id);
      // Names longer than a page tile are cut off, so the full name, and a family's variant, show on hover (UI-001).
      const full = family && template.spreads[id].label !== name(id) ? name(id) + ' · ' + template.spreads[id].label : name(id);
      return <button key={tile(id)} type="button" role="radio" disabled={pending || unavailable} aria-checked={checked} aria-label={name(id)}
        aria-description={description || undefined} title={full}
        draggable={!pending && !unavailable} onDragStart={(event) => event.dataTransfer.setData(layoutMime, id)}
        className={'layout-option' + (family ? ' layout-family' : '') + (blank ? ' layout-blank' : '') + (unavailable ? ' layout-unavailable' : '')}
        style={{ gridColumn: !compact && item?.span === 'spread' ? 'span 2' : 'span 1' }}
        onClick={() => { if (!checked) choose(blank ? undefined : choices.find((choice) => tile(choice) === tile(id)) ?? id); }}>
        {!failed && <ArtworkPreview aspectRatio={coverRatio ?? (blank || item?.span === 'page' ? format.pageWidth : format.spreadWidth) / format.height}
          src={picture(id)} />}
        {/* Compact, the artwork tiles show names on hover only; a failed capture keeps its labels, so its buttons can be chosen. */}
        <span className="layout-option-label" style={failed && compact ? { display: 'flex' } : undefined}>
          <span className="layout-option-name">{blank ? 'Blank' : name(id)}</span>
          {family && <span className="layout-option-variants" aria-hidden="true"><Icon name="cog" size={16} /></span>}
        </span>
      </button>;
    })}
  </div>;
}

function KeptContent({ summary, spread, template, kept, label, settings, writable, place, discard, expanded, setExpanded, replaced = false }: {
  summary: ProjectSummary; spread: SpreadState; template: TemplateInfo; kept: KeptItem[]; label: string;
  expanded: boolean; setExpanded: (open: boolean) => void; replaced?: boolean;
  settings: string[]; writable: boolean; place: (from: KeptItem, to: ContentTarget) => void; discard: (item: KeptItem, name: string) => void;
}) {
  const elementName = (id: string) => Object.values(template.spreads).find((item) => Object.hasOwn(item.elements, id))?.elements[id].label ?? id;
  return <details open={expanded} className="panel-section kept-content" onToggle={(event) => setExpanded(event.currentTarget.open)}>
    <summary>{replaced ? 'Replaced' : 'Set aside'}{label ? ' · ' + label : ''}</summary>
    <ul className="kept-list">{kept.map((item) => {
      // A photo set kept as a whole is one entry, named by its set and count; it returns with a layout that has the set.
      const name = item.items ? item.label + ' · ' + item.items.length : sourceTitle(summary, item.kind, item.source);
      const from = item.items ? { box: item.items.length === 1 ? '1 photo' : item.items.length + ' photos' } : boxLabel(template.spreads, item.id);
      const targets = item.items ? [] : shownContentTargets(spread, template.spreads, item.kind);
      return <li key={item.location + ':' + item.id + ':' + (item.displaced ?? '')} className="kept-item" draggable={writable && !item.items}
        onDragStart={(event) => {
          event.dataTransfer.setData(item.kind === 'photo' ? photoMime : textMime, item.source);
          event.dataTransfer.setData(keptMime, JSON.stringify({ spread: spread.id, box: item.id, ...item }));
        }}>
        {item.kind === 'photo' && summary.photos[item.source] ? <img className="kept-thumb" src={summary.photos[item.source]} alt="" draggable={false} />
          : <span className="kept-thumb kept-thumb-empty">{item.kind === 'photo' ? 'Missing' : 'Text'}</span>}
        <div className="kept-info"><span className="kept-name">{name}</span>
          <span className="muted">{(from ? from.box : 'Box ' + item.id) + ' · ' + locationLabel(item.location)}</span>
          <div className="kept-actions"><select aria-label={'Place ' + name + ' in'} value="" disabled={!targets.length}
            onChange={(event) => { const target = targets[Number(event.target.value)]; if (event.target.value && target) place(item, target); }}>
            <option value="">{targets.length ? 'Place in…' : item.items ? 'Shows in a layout with this set' : 'No ' + (item.kind === 'photo' ? 'photo' : 'text') + ' box in this layout'}</option>
            {targets.map((target, i) => <option key={(target.page ?? 'spread') + ':' + target.box} value={String(i)}>
              {(target.page ? target.page + ' page · ' : '') + target.label + (target.source ? ' · swap with ' + sourceTitle(summary, item.kind, target.source) : '')}
            </option>)}
          </select><button type="button" className="link" aria-label={'Discard ' + name} onClick={() => discard(item, name)}>Discard</button></div>
        </div>
      </li>;
    })}</ul>
    {settings.length > 0 && <p className="muted">Settings kept for {settings.map(elementName).join(', ')}.</p>}
  </details>;
}

// A photo set's row in the list of a spread's boxes (issue 423): its label and count, collapsed, and on a click its
// items in order, each opening its editor as a photo box's row does (Replace Photo…, Remove). Items beyond the set's
// `max` are listed too, as not shown: the canvas does not draw them, so this is where the over-max warning is fixed,
// and each has a Remove of its own beside it, as its editor has no place on the page to open from.
function SetRow({ summary, spread, template, definition, set, label, currentContent, flash, items, highlight, open, remove, compact }: {
  summary: ProjectSummary; spread: SpreadState; template: TemplateInfo; definition: TemplateInfo['spreads'][string]; set: string; label: string; currentContent?: string; flash?: string;
  items: Map<string, HTMLElement>; highlight: (id?: string) => void; open: (owner: { type: 'photo'; id: string }) => void;
  remove: (key: string, name: string) => void;
  // In the compact Inspector the set and its photos are icons, each named on hover.
  compact?: boolean;
}) {
  const keys = setItemKeys(definition, spread, set, { beyondMax: true });
  const max = (definition.boxes[set] as { max?: number }).max;
  const [expanded, setExpanded] = useState(false);
  const first = keys.length ? spread.boxes[keys[0]]?.photo : undefined;
  return <li>
    <button type="button" className="content-item" aria-expanded={expanded} aria-label={label + ', ' + keys.length + (keys.length === 1 ? ' photo' : ' photos')}
      title={compact ? label + ' · ' + keys.length : undefined} onClick={() => setExpanded(!expanded)}>
      {first && summary.photos[first] ? <img className="content-thumb" src={summary.photos[first]} alt="" />
        : <span className="content-thumb content-kind" aria-hidden="true"><Icon name="picture" size={18} /></span>}
      <span className="content-text">
        <span className="content-label">{label + ' · ' + keys.length}</span>
        <span className="content-state muted">{keys.length ? (expanded ? 'Hide photos' : 'Show photos') : 'Drop photos on the set to add them'}</span>
      </span>
      <Icon name="chevron" size={13} />
    </button>
    {expanded && keys.length > 0 && <ul className="content-list set-items">{keys.map((key, index) => {
      const photo = spread.boxes[key]?.photo;
      const name = boxDeclaration(definition, spread, key, { beyondMax: true })?.label ?? key;
      const over = max !== undefined && index >= max;
      return <li key={key} className={over ? 'set-item-over' : undefined}>
        <button type="button" className={'content-item' + (flash === key ? ' flash' : '')} aria-label={'Edit ' + name}
          title={compact ? name : undefined} aria-current={currentContent === 'photo:' + key || undefined}
          ref={(element) => { if (element) items.set(key, element); else items.delete(key); }}
          onMouseEnter={() => highlight(key)} onMouseLeave={() => highlight()} onFocus={() => highlight(key)} onBlur={() => highlight()}
          onClick={() => open({ type: 'photo', id: key })}>
          {photo && summary.photos[photo] ? <img className="content-thumb" src={summary.photos[photo]} alt="" />
            : <span className="content-thumb content-kind" aria-hidden="true"><Icon name="picture" size={18} /></span>}
          <span className="content-text">
            <span className="content-label">{name}</span>
            <span className="content-state muted">{over ? 'Not shown: over the limit of ' + max : contentState(summary, spread, key, 'photo', template)}</span>
          </span>
          <Icon name="pencil" size={13} />
        </button>
        {over && <button type="button" className="link" aria-label={'Remove ' + name} onClick={() => remove(key, name)}>Remove</button>}
      </li>;
    })}</ul>}
  </li>;
}

// What a spread shows, for the list of its boxes and elements: a photo's title, a text's file, an element's editor.
function contentState(summary: ProjectSummary, spread: SpreadState, id: string, kind: 'photo' | 'markdown' | 'element', template: TemplateInfo,
  flow?: { part: number; parts: number }) {
  if (kind === 'element') {
    const editor = template.spreads[spread.definition]?.elements[id]?.editor;
    return editor ? (editor.label ?? 'Custom editor') : 'Settings';
  }
  const state = spread.boxes[id];
  if (kind === 'photo') return state?.photo ? summary.photoIndex[state.photo]?.title || (summary.photos[state.photo] ? state.photo : summary.sources?.['photo:' + state.photo]?.pending ? 'Loading photo…' : 'Missing photo') : 'Empty';
  if (!state?.text) return 'No text';
  const name = summary.project.texts[state.text] ? sourceFileName(summary.project.texts[state.text]) : 'Missing text';
  return flow && flow.parts > 1 ? name + ' · ' + flow.part + ' of ' + flow.parts : name;
}

// Shows either the selected spread or the selected source, never both. For a spread: its layout, the settings the
// page does not already edit, content kept for other layouts, and a list of its boxes and elements. Boxes and
// elements are edited where they are on the page; the list opens the same editors, also for empty, hidden or
// overlapping ones, and from the keyboard.
// The settings each layout's page edits itself, by template and layout (see `claimed` below): as the book view last
// showed the layout, or as the Layout section's previews draw it, so a layout change shows the right settings at once.
const editedOnPage = new Map<string, string[]>();
const layoutKey = (templateHash: string | undefined, definition: string) => JSON.stringify([templateHash ?? '', definition]);
function contextMenuKey(event: KeyboardEvent<HTMLElement>) {
  if (event.key !== 'ContextMenu' && !(event.shiftKey && event.key === 'F10')) return;
  event.preventDefault();
  event.currentTarget.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
}

export function Inspector({ summary, spread, source, template, render, usage, edit, highlight,
  select, quickLook, focus, targets = [], currentContent, open, openTarget, place, familyPicker, writable, page, chooseLayout, holdPreviews, coverRatio, targetsStale, showSource, editCaption, adopt, compact = false }: {
  summary: ProjectSummary; writable: boolean; spread: SpreadState; page?: PageSide; source?: SourceRef; template?: TemplateInfo; render?: RenderStatus; usage: SourceUsage;
  edit: (change: Edit, notice?: string | (() => string), selected?: string, canvasId?: string, operations?: EditOperations) => void;
  highlight: (id?: string) => void; select: (spread: string) => void;
  quickLook: () => void; focus?: { box: string; at: number };
  targets?: InspectorTarget[]; currentContent?: string; open: (owner: { type: 'photo' | 'markdown' | 'element'; id: string }) => void;
  openTarget: (target: InspectorTarget) => void;
  place: (from: KeptItem, to: ContentTarget) => void;
  chooseLayout?: (definition?: string) => void;
  familyPicker?: ReactNode;
  // While the book view renders a change, the layout previews wait: they share its render process, and the book
  // view is what the user is looking at. The previews shown so far stay until then.
  holdPreviews?: boolean;
  coverRatio?: number;
  // The book view still shows this spread with another layout, so `targets` are that layout's (beta finding F-035).
  targetsStale?: boolean;
  // Shows a placed photo or text in Quick Look, or selects it in Assets, where its caption and other details are edited.
  showSource?: (source: SourceRef, action: 'preview' | 'assets') => void;
  // Opens the caption of a box's photo, where the box is edited (UI-014).
  editCaption?: (box: string) => void;
  // Takes the book as an asset action in a source's inspector left it, such as Locate… of a text away from this Mac.
  adopt?: (next: ProjectSummary) => void;
  // A compact Inspector is a rail, like the Sidebar's: the layout previews in a column, then what is on the spread, as
  // icons. Each shows its name on hover; the rest, a selected asset's details among it, shows with the panel expanded.
  compact?: boolean;
}) {
  const items = useRef(new Map<string, HTMLElement>());
  const heldSettings = useRef<{ key: string; section: ReactNode }>(undefined);
  const [flash, setFlash] = useState<string>();
  const [keptOpen, setKeptOpen] = useState(false);
  const [replacedOpen, setReplacedOpen] = useState(false);
  const sheet = spread;
  const cover = sheet.id === coverInstance;
  const selectedPage = sheet.split ? page ?? 'left' : undefined;
  spread = scopeSpread(sheet, selectedPage) ?? { id: sheet.id, definition: '', params: {}, boxes: {}, elements: {} };
  // A click on a box in the book points out its entry here.
  useEffect(() => {
    if (!focus || source) return;
    const item = items.current.get(focus.box);
    if (!item) return;
    const panel = item.closest<HTMLElement>('.inspector');
    if (panel) revealIn(panel, item, true);
    setFlash(focus.box);
    const timer = setTimeout(() => setFlash(undefined), 900);
    return () => clearTimeout(timer);
  }, [focus, source]);
  const definition = template?.spreads[spread.definition];
  function changeSpread(update: (spread: SpreadState) => void, notice?: string | (() => string), allowPages = false) {
    edit(({ project }) => {
      const current = sheetIn(project, spread.id);
      if (!current) return;
      if (!allowPages && (!!current.split !== !!sheet.split || (scopeSpread(current, selectedPage)?.definition ?? '') !== spread.definition)) return;
      const selected = allowPages ? current : current.split ? scopeSpread(current, selectedPage) : current;
      if (selected) { update(selected); if (!allowPages) keepSets(current, current.split ? selectedPage : undefined, selected); }
    }, notice);
  }
  function discardKept(item: KeptItem, notice: string) {
    if (!template) return;
    const { change, operations } = keptEdit(template, sheet.id, item);
    edit(change, notice, undefined, undefined, operations);
  }
  const allKept = template ? keptItems(sheet, template.spreads) : [];
  const kept = allKept.filter((item) => !item.replaced);
  const replaced = allKept.filter((item) => item.replaced);
  const keptLabel = [
    ['photo', 'photo', 'photos'], ['text', 'text', 'texts'],
  ].map(([kind, one, many]) => {
    const n = kept.filter((item) => item.kind === kind).reduce((sum, item) => sum + (item.items?.length ?? 1), 0);
    return n ? n + ' ' + (n === 1 ? one : many) : '';
  }).filter(Boolean).join(', ');
  const keptSettings = template ? keptElements(spread, template.spreads) : [];
  // Spread settings the page edits, through ctx.Text, ctx.edit or a box or element marked with them, are edited
  // there and left out here. An element with its own editor opens that editor, which edits only the element, so
  // settings marked on it stay here.
  // Spread parameters edited elsewhere: by a marked node on the page (other than one inside an element with its own
  // editor, which opens that editor instead), or by an element editor that declares them.
  const measured = settingsOnPage(targets, definition);
  // Which settings the page edits is known only once the book view shows the layout. Right after a layout change it
  // still shows the previous one, whose fields hid or showed the wrong settings until the change had rendered: the
  // section went blank for a moment. The fields a layout was last seen to edit stand in meanwhile.
  const shownKey = layoutKey(summary.templateHash, spread.definition);
  if (!targetsStale && definition) editedOnPage.set(shownKey, [...measured]);
  const remembered = targetsStale ? editedOnPage.get(shownKey) : undefined;
  const claimed = remembered ? new Set(remembered) : measured;
  // The layout's settings as the model describes them, without those the page edits (`claimed`). The section is as the saved
  // book has it, so typing in a field never rebuilds it.
  const model = usePanelModel(template, summary.project, { sheet: sheet.id, ...(selectedPage ? { page: selectedPage } : {}) }, { onPage: [...claimed] });
  const layout = model?.sections.find(({ id }) => id === 'layout');
  // A layout not shown yet keeps this spread's section as it was, not editable, until the book view shows it.
  const sectionKey = sheet.id + ':' + (selectedPage ?? '');
  const held = targetsStale && !remembered && definition && heldSettings.current?.key === sectionKey ? heldSettings.current.section : undefined;
  // Marked nodes that are not a box or element, such as a ctx.Text heading, in reading order: listed with the
  // boxes and elements, so every editor on the page can be opened from the keyboard.
  const marked = template ? targets.filter((target) => !target.owner)
    .filter((target, i, all) => all.findIndex((other) => other.edits.join(' ') === target.edits.join(' ')) === i)
    .sort((a, b) => a.order - b.order)
    .flatMap((target) => {
      const fields = target.edits.map((path) => resolveEditPath(template, spread.definition, path, selectedPage, spread)).filter((field) => !!field);
      if (!fields.length) return [];
      const value = readEdit(summary.project, sheet, fields[0]);
      const text = typeof value === 'string' ? value : String(value ?? '');
      const param = fields[0].param;
      // A formatted string is listed by its visible text, without markers.
      return [{ target, label: fields.map(({ param }) => param.label).join(', '), value: param.type === 'string' && param.markdown === 'inline' ? plainFormatted(text) : text }];
    }) : [];
  const flow = render?.state === 'ready' ? render.flow : undefined;
  // The layout's settings this inspector edits; the rest are edited on the page.
  const settingIds = Object.keys(definition?.parameters ?? {}).filter((id) => !claimed.has(id));
  const contents = definition ? [
    // A photo set is one row of its own, which lists its items (SetRow).
    ...Object.entries(definition.boxes).map(([id, box]) => ({ id, kind: box.type, label: box.label })),
    ...Object.entries(definition.elements).map(([id, element]) => ({ id, kind: 'element' as const, label: element.label })),
  ] : [];
  const header = <>
  </>;
  const layoutPicker = template && <LayoutPicker coverRatio={coverRatio} summary={summary} spread={sheet} template={template} page={page} hold={holdPreviews} compact={compact} choose={chooseLayout ?? ((next) => {
    let consequence = '';
    changeSpread((item) => { consequence = describeLayoutChange(switchLayout(item,
      editorLayoutTarget(template.spreads, next, template.format, { index: summary.project.spreads.findIndex(({ id }) => id === item.id), count: summary.project.spreads.length }, page), template.spreads));
    }, () => consequence, true);
  })} />;
  const contentList = template && (contents.length > 0 || marked.length > 0) && <ul className="content-list">
    {marked.map(({ target, label, value }) => <li key={spread.id + ':' + target.edits.join(' ')}>
      <button type="button" className="content-item" aria-label={'Edit ' + label} title={compact ? label : undefined}
        aria-current={currentContent === 'field:' + target.edits.join(' ') || undefined} onClick={() => openTarget(target)}>
        <span className="content-thumb content-kind" aria-hidden="true">Aa</span>
        <span className="content-text">
          <span className="content-label">{label}</span>
          <span className="content-state muted">{value || 'Empty'}</span>
        </span>
        <Icon name="pencil" size={13} />
      </button>
    </li>)}
    {contents.map(({ id, kind, label }) => {
      if (kind === 'photoSet') return <SetRow key={spread.id + ':' + id} summary={summary} spread={spread} template={template} definition={definition!} set={id} label={label} compact={compact}
        currentContent={currentContent} flash={flash} items={items.current} highlight={highlight} open={open}
        remove={(key, name) => changeSpread((current) => takePhotoOut(current, key), name + ' removed from ' + label)} />;
      const box = spread.boxes[id];
      const photo = kind === 'photo' ? box?.photo : undefined;
      const placed: SourceRef | undefined = photo ? { kind: 'photo', id: photo }
        : kind === 'markdown' && box?.text ? { kind: 'text', id: box.text } : undefined;
      return <li key={spread.id + ':' + id}>
        <button type="button" className={'content-item' + (flash === id ? ' flash' : '')} aria-label={'Edit ' + label} title={compact ? label : undefined}
          aria-current={currentContent === kind + ':' + id || undefined}
          ref={(element) => { if (element) items.current.set(id, element); else items.current.delete(id); }}
          onMouseEnter={() => highlight(id)} onMouseLeave={() => highlight()} onFocus={() => highlight(id)} onBlur={() => highlight()}
          onClick={() => open({ type: kind, id })}
          onKeyDown={placed && showSource ? contextMenuKey : undefined}
          aria-keyshortcuts={placed && showSource ? 'Shift+F10' : undefined}
          onContextMenu={async (event) => {
            // Like the canvas's menu for a box: the placed photo or text, in Quick Look or in Assets (UI-003).
            if (!placed || !showSource) return;
            event.preventDefault();
            const result = await window.imageflow?.showContextMenu([...(placed.kind === 'photo' && editCaption && writable ? ['box-edit-caption' as const] : []), 'asset-preview', 'box-show-assets'], assetMenuState(false));
            if (result?.command === 'box-edit-caption') editCaption?.(id);
            else if (result?.command === 'asset-preview') showSource(placed, 'preview');
            else if (result?.command === 'box-show-assets') showSource(placed, 'assets');
          }}>
          {photo && summary.photos[photo]
            ? <img className="content-thumb" src={summary.photos[photo]} alt="" />
            : <span className={'content-thumb content-kind' + (placed || kind === 'element' ? ' filled' : '')} aria-hidden="true"><Icon name={kind === 'photo' ? 'picture' : kind === 'markdown' ? 'document' : 'cog'} size={18} /></span>}
          <span className="content-text">
            <span className="content-label">{label}</span>
            <span className="content-state muted">{contentState(summary, spread, id, kind, template, flow?.[spread.id + ':' + (selectedPage ? selectedPage + ':' : '') + id])}</span>
          </span>
          <Icon name="pencil" size={13} />
        </button>
      </li>;
    })}
  </ul>;
  if (!compact && source) {
    return <aside className="inspector" aria-label="Inspector">
      {header}
      <SourceInspector summary={summary} source={source} template={template} render={render} usage={usage} writable={writable}
        edit={edit} select={select} quickLook={quickLook} adopt={adopt} />
    </aside>;
  }
  const fields = template && definition && settingIds.length > 0 ? <>
    {/* Keyed by spread: a rejected or unsaved draft must not carry over to another spread's field. */}
    <ModelFields key={spread.id + ':' + (selectedPage ?? '') + ':' + spread.definition} nodes={layout?.nodes ?? []} values={layout?.values ?? {}}
      update={({ target, param }, value) => {
        // The write is by the model's address, and only for a field of this very sheet and page; `changeSpread` then
        // refuses it if the sheet's layout changed under the edit.
        if (!fieldIsOn(target, sheet.id, selectedPage)) return;
        changeSpread((item) => writeFieldIn(item, target, value), param.label + ' updated');
      }} />
  </> : null;
  // A layout whose page settings are not known yet keeps this spread's fields as they were, not editable.
  // A layout without settings holds nothing: no empty section meanwhile.
  const settingsFields = held !== undefined ? held && <fieldset disabled>{held}</fieldset> : (heldSettings.current = { key: sectionKey, section: fields }).section;
  return <aside className={compact ? 'inspector inspector-compact' : 'inspector'} aria-label="Inspector">
    {!compact && header}
    <fieldset disabled={!writable}>
      {template && <PanelSection id="inspector.layout" title="Layout" alwaysOpen={compact}>
        {!compact && !definition && spread.definition && <p className="error-text">{cover ? 'The cover' : 'This spread'} uses a layout the template no longer has: {spread.definition}.</p>}
        {layoutPicker}
      </PanelSection>}
      {/* The selection's own settings, the layout's variant first: a sibling of Layout, so collapsing the layout
          choice leaves them in reach. */}
      {!compact && template && definition && (familyPicker || settingsFields) && <PanelSection id="inspector.settings" title={cover ? 'Cover settings' : selectedPage ? 'Page settings' : 'Spread settings'}
        summaryProps={settingIds.length === 0 ? undefined : { onKeyDown: contextMenuKey, onContextMenu: async (event) => {
          event.preventDefault();
          // Only the settings this section shows, and only while one of them differs from its default: what is edited on the page stays.
          const defaults = resolveParams(definition.parameters, {});
          const changed = settingIds.some((id) => Object.hasOwn(spread.params, id) && !sameValue(spread.params[id], defaults[id]));
          const result = await window.imageflow?.showContextMenu([{ command: 'reset-defaults', enabled: changed }], assetMenuState(false));
          if (result?.command === 'reset-defaults') changeSpread((item) => { for (const id of settingIds) delete item.params[id]; }, (cover ? 'Cover' : selectedPage ? 'Page' : 'Spread') + ' settings reset');
        } }}>
        {familyPicker}
        {settingsFields}
      </PanelSection>}
      {template && (contents.length > 0 || marked.length > 0) && <PanelSection id="inspector.contents" title={cover ? 'On the cover' : selectedPage ? 'On this page' : 'On this spread'}
        className="spread-contents" alwaysOpen={compact}>
        {contentList}
      </PanelSection>}
      {!compact && template && (kept.length > 0 || keptSettings.length > 0) && <KeptContent summary={summary} spread={sheet} template={template}
        expanded={keptOpen} setExpanded={setKeptOpen} kept={kept} label={keptLabel} settings={keptSettings} writable={writable} place={place}
        discard={(item, name) => discardKept(item, (item.items ? item.label : name) + ' removed from ' + (cover ? 'the cover' : 'this spread'))} />}
      {!compact && template && replaced.length > 0 && <KeptContent summary={summary} spread={sheet} template={template}
        expanded={replacedOpen} setExpanded={setReplacedOpen} kept={replaced} label={String(replaced.length)} settings={[]} writable={writable} place={place} replaced
        discard={(item, name) => discardKept(item, name + ' discarded')} />}

    </fieldset>
  </aside>;
}
