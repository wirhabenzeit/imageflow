import { useEffect, useRef, useState } from 'react';
import { CaptionField } from './CaptionField';
import { CloseButton, useBarFlyout } from './EditingBar';
import { Field } from './Fields';
import type { EditOperation, DesktopApi, ProjectSummary } from './desktop';
import type { SourceUsage } from './editing';
import { boxBase } from './project';
import { takePhotoOut } from './photo-sets';
import type { SpreadState } from './project';
import { textChoices, textMenuChoices } from './source-items';
import { photoName, sourceEntries } from './source-locations';
import { textSourceMenu } from './edit-bar';
import type { EditBarItem } from './edit-bar';
import { openMarkdown } from './markdown-open';
import type { SourceRef } from './source-items';
import { centered, placementIn, setPlacement } from './spread';
import type { Placement } from './spread';

// The platform's part of a box editor: what fills the box. Photos and Markdown are ImageFlow's own content, so
// their assignment, crop and text flow are edited here, next to the template's box parameters, wherever the box
// is edited (its popover on the page, or the crop toolbar of a selected photo).

/** `operation` says the same as a command about the box, from the layout as the update left it. The caller knows where the box is. */
export type BoxOperation = (spread: PhotoLayout) => EditOperation | undefined;
type Change<T = SpreadState> = (update: (spread: T) => void, notice: string, operation: BoxOperation) => void;
type PhotoLayout = Pick<SpreadState, 'definition' | 'boxes'>;
/** Takes a crop that was entered as numbers or reset, for a caller that says what the user did rather than change the layout. */
type SetCrop = (placement: Placement, notice: string) => void;

/** The crop a box has, as the command that sets it. */
const cropOperation = ({ boxes, definition }: PhotoLayout, box: string) =>
  boxes[box]?.photo ? { op: 'set_crop', ...placementIn(boxes[box], definition) } : undefined;

// What a box's editor and the crop toolbar's menu do with its photo: choose another, take it out, and its crop as numbers.
export function boxPhoto({ summary, spread, box, label, change, setCrop, assigned: reassigned }: {
  summary: ProjectSummary; spread: PhotoLayout; box: string; label: string; change: Change<PhotoLayout>; setCrop?: SetCrop;
  // Called after the photo is replaced or removed, such as to end a selection that showed the old photo.
  assigned?: () => void;
}) {
  const state = spread.boxes[box];
  const assigned = state?.photo;
  const placement = placementIn(state, spread.definition);
  function choose(photo: string) {
    if (!photo || photo === assigned) return;
    reassigned?.();
    change((item) => { item.boxes[box] = { ...boxBase(item.boxes[box]), photo }; },
      (summary.photoIndex[photo]?.title || photo) + ' placed in ' + label, () => ({ op: 'assign_source', kind: 'photo', source: photo }));
  }
  function remove() {
    reassigned?.();
    // A set item goes with its photo; a fixed box is emptied.
    change((item) => takePhotoOut(item, box), 'Photo removed from ' + label, () => ({ op: 'clear_box' }));
  }
  const fields = <div className="crop-values-fields">
    {([['centerX', 'Horizontal'], ['centerY', 'Vertical'], ['zoom', 'Zoom']] as const).map(([key, name]) =>
      <Field key={key}
        param={{ type: 'number', label: name, default: centered[key], min: key === 'zoom' ? 1 : 0, max: key === 'zoom' ? 20 : 1, step: .01 }}
        value={placement[key]}
        change={(value) => setCrop ? setCrop({ ...placement, [key]: value }, 'Crop updated') : change((item) => {
          const state = item.boxes[box];
          if (state?.photo) setPlacement(state, item.definition, { ...placementIn(state, item.definition), [key]: value });
        }, 'Crop updated', (item) => cropOperation(item, box))} />,
    )}
  </div>;
  return { assigned, placement, choose, remove, fields };
}
export type BoxPhoto = ReturnType<typeof boxPhoto>;

// Choose, replace or remove the photo of a box from the keyboard; the canvas and photo strip are drag-only.
export function PhotoContent({ summary, spread, box, label, change, setCrop, inspect, adjustCrop, cropping, values = false, assigned: reassigned, caption }: {
  summary: ProjectSummary; spread: PhotoLayout; box: string; label: string; change: Change<PhotoLayout>; setCrop?: SetCrop;
  // Called after the photo is replaced or removed, such as to end a selection that showed the old photo.
  assigned?: () => void;
  inspect?: (source: SourceRef) => void; adjustCrop?: () => void;
  // The caption of the box's photo, edited below it (UI-014); the crop toolbar has a button of its own.
  // `printed` is false where the layout never prints the caption (CaptionField); the field shows there only when asked for,
  // with Edit Caption… (`autoFocus`), as the toolbar's Caption… button does (UI-017), or `always`, as in the Cover
  // Inspector, which has no Edit Caption… of its own.
  caption?: { usage: SourceUsage; save: (photo: string, caption: string) => void; autoFocus?: boolean; done?: () => void; printed?: boolean; always?: boolean };
  // The crop as numbers, for frames the template rotates, where dragging the photo is not available.
  cropping?: boolean; values?: boolean;
}) {
  const state = spread.boxes[box];
  const { assigned, placement, choose, remove: removePhoto, fields } = boxPhoto({ summary, spread, box, label, change, setCrop, assigned: reassigned });
  const ownCrop = !!state?.crops && Object.hasOwn(state.crops, spread.definition);
  const moved = placement.zoom !== 1 || placement.centerX !== centered.centerX || placement.centerY !== centered.centerY;
  const pick = <select className="box-photo-pick" aria-label={(assigned ? 'Replace photo in ' : 'Choose photo for ') + label} value=""
    onChange={(event) => choose(event.target.value)}>
    <option value={assigned ?? ''}>{assigned ? 'Replace Photo…' : 'Choose Photo…'}</option>
    {Object.entries(summary.photoIndex).filter(([photo]) => photo !== assigned).map(([photo, entry]) =>
      <option key={photo} value={photo} disabled={!summary.photos[photo]}>
        {photoName(summary, photo) + (summary.photos[photo] ? '' : ' (missing)')}</option>)}
  </select>;
  const remove = assigned && <button type="button" className="link" onClick={removePhoto}>Remove</button>;
  const cropValues = values && assigned && <details className="crop-values"><summary>Crop values</summary>{fields}</details>;
  return <div className="box-content">
    <div className="box-photo">
      {assigned && summary.photos[assigned]
        ? <button type="button" className="box-photo-thumb" title="Show photo" disabled={!inspect} onClick={() => inspect?.({ kind: 'photo', id: assigned })}>
            <img src={summary.photos[assigned]} alt="" />
          </button>
        : <span className="box-photo-empty">{!assigned ? 'Empty' : summary.sources?.['photo:' + assigned]?.pending ? 'Loading…' : 'Missing'}</span>}
      <div className="box-photo-info">
        <span className="box-photo-name">{assigned ? summary.photoIndex[assigned]?.title || assigned : 'No photo'}</span>
        {/* Choosing replaces the crop. */}
        {pick}
        {remove}
      </div>
    </div>
    {assigned && !cropping && <div className="crop-controls">
      <p className="muted crop-summary">{[placement.zoom !== 1 ? 'Zoomed ' + placement.zoom.toFixed(1) + '×' : '',
        moved ? 'Moved' : '', moved && !ownCrop ? 'From another layout' : ''].filter(Boolean).join(' · ')}</p>
      <div className="box-actions">
        {adjustCrop && <button type="button" onClick={adjustCrop}>Adjust Crop</button>}
        <button type="button" disabled={!moved} onClick={() => setCrop ? setCrop(centered, 'Crop reset') : change((item) => {
          if (item.boxes[box]?.photo) setPlacement(item.boxes[box], item.definition, centered);
        }, 'Crop reset', (item) => cropOperation(item, box))}>Reset Crop</button>
      </div>
      {cropValues}
    </div>}
    {assigned && caption && summary.photoIndex[assigned] && (caption.printed !== false || caption.autoFocus || caption.always) && <CaptionField key={assigned} summary={summary} photo={assigned} usage={caption.usage}
      autoFocus={caption.autoFocus} done={caption.done} printed={caption.printed} save={(text) => caption.save(assigned, text)} />}
  </div>;
}

// The panels of the crop toolbar's photo actions (the three dots, `CropBar`): choosing another photo, and the crop as
// numbers. They are beside the menu that opens them, so clicking them keeps the crop session active; Escape closes the
// innermost panel before the canvas handles it.
export function CropPhotoPanel({ summary, photo: { assigned, choose, fields }, label, view, setView }: {
  summary: ProjectSummary; photo: BoxPhoto; label: string; view: 'photos' | 'values'; setView: (view?: 'photos' | 'values') => void;
}) {
  const panel = useRef<HTMLDivElement | null>(null);
  // The toolbar's part that holds the menu and this panel.
  const root = useRef<HTMLElement | null>(null);
  function close() {
    setView(undefined);
    root.current?.querySelector<HTMLElement>('.action-menu-trigger')?.focus({ preventScroll: true });
  }
  useEffect(() => {
    (panel.current?.querySelector<HTMLElement>('.crop-photo-choices button:not(:disabled), input') ?? panel.current?.querySelector('button'))?.focus({ preventScroll: true });
  }, [view]);
  useBarFlyout(true, root, (escape) => { if (escape) close(); else setView(undefined); });
  return <div ref={(node) => { panel.current = node; root.current = node?.parentElement ?? null; }} className="bar-flyout crop-action-panel" role="dialog" aria-label={view === 'photos' ? 'Replace photo in ' + label : 'Crop values'}>
    <header><strong>{view === 'photos' ? 'Replace photo' : 'Crop values'}</strong><CloseButton label="Close photo actions" close={close} /></header>
    {view === 'values' ? fields : <div className="crop-photo-choices" onKeyDown={(event) => {
      if (!['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End'].includes(event.key)) return;
      event.preventDefault();
      const buttons = [...event.currentTarget.querySelectorAll<HTMLButtonElement>('button:not(:disabled)')];
      const at = buttons.indexOf(document.activeElement as HTMLButtonElement);
      const step = event.key === 'ArrowLeft' ? -1 : event.key === 'ArrowRight' ? 1 : event.key === 'ArrowUp' ? -2 : 2;
      buttons[event.key === 'Home' ? 0 : event.key === 'End' ? buttons.length - 1 : Math.max(0, Math.min(buttons.length - 1, at + step))]?.focus();
    }}>
      {Object.entries(summary.photoIndex).filter(([photo]) => photo !== assigned).map(([photo, entry]) =>
        <button type="button" key={photo} data-photo={photo} disabled={!summary.photos[photo]} onClick={() => choose(photo)}>
          {summary.photos[photo] && <img src={summary.photos[photo]} alt="" loading="lazy" />}
          <span>{entry.title || photo}{!summary.photos[photo] && ' (missing)'}</span>
        </button>)}
      {Object.keys(summary.photoIndex).filter((photo) => photo !== assigned).length === 0 && <p className="muted">Import another photo to replace this one.</p>}
    </div>}
  </div>;
}

// The Markdown box's text source: its menu as the edit bar describes it (`textSourceMenu`), and what each choice does.
export function textSource({ summary, spread, box, label, change, importText, flow, quickLook, failure, api = window.imageflow }: {
  summary: ProjectSummary; spread: SpreadState; box: string; label: string; change: Change;
  quickLook?: (source: SourceRef) => void; importText: () => void; flow?: { part: number; parts: number };
  failure?: (message: string) => void;
  /** Where a page that has no `window.imageflow` (the native app's sheet alone) opens a text or its file. */
  api?: Pick<DesktopApi, 'showMarkdown' | 'sourceAction'>;
}) {
  const assigned = spread.boxes[box]?.text;
  const choices = textChoices(summary);
  const name = assigned ? choices.find(([id]) => id === assigned)?.[1] ?? 'Missing text' : 'No text';
  async function editText(id: string) {
    if (!api) return;
    try { const result = await openMarkdown(api, { id }); if ('error' in result) failure?.(result.error); }
    catch { failure?.('Could not open the Markdown editor.'); }
  }
  // Show in Finder and Edit in Default App say what went wrong, as Edit Text… does.
  async function fileAction(action: 'reveal' | 'open' | 'open-app', id: string) {
    const fallback = action === 'reveal' ? 'Could not show the file in Finder.' : 'Could not open the file.';
    try { const result = await api?.sourceAction({ action, key: 'markdown:' + id }); if (result && 'error' in result) failure?.(result.error); }
    catch (error) { failure?.(error instanceof Error ? error.message : fallback); }
  }
  function assign(value?: string) {
    change((item) => {
      item.boxes[box] = { ...boxBase(item.boxes[box]), ...(value ? { text: value } : {}) };
    }, value ? (choices.find(([id]) => id === value)?.[1] ?? value) + ' placed in ' + label : 'Text removed from ' + label,
    () => value ? { op: 'assign_source', kind: 'text', source: value } : { op: 'clear_box' });
  }
  // The text's own editor first, and the book's other texts in a submenu: dragging a text onto the box is the usual way
  // to place one (F-043). Quick Look and the default app are offered only for a text linked from outside the book, and
  // Show in Finder not for a text whose file is missing, as in an asset's menu.
  const menu = textSourceMenu({
    name, flow, assigned: !!assigned,
    readable: !!assigned && summary.texts[assigned] !== undefined,
    present: !!assigned && summary.sources?.['markdown:' + assigned]?.state === 'available',
    linked: !!assigned && sourceEntries(summary).some((entry) => entry.key === 'markdown:' + assigned && entry.kind === 'markdown' && entry.linked),
    quickLook: !!quickLook, others: textMenuChoices(summary).filter(({ id }) => id !== assigned),
    openIn: assigned ? summary.sources?.['markdown:' + assigned]?.openIn : undefined,
  });
  function choose(option: string) {
    if (option.startsWith('assign-text:')) assign(option.slice('assign-text:'.length));
    else if (option === 'import-text') importText();
    else if (option === 'remove-text') assign();
    else if (!assigned) return;
    else if (option === 'edit-text') void editText(assigned);
    else if (option === 'quick-look') quickLook?.({ kind: 'text', id: assigned });
    else if (option === 'open-in-app') void fileAction('open-app', assigned);
    else if (option === 'open-file') void fileAction('open', assigned);
    else if (option === 'reveal-file') void fileAction('reveal', assigned);
  }
  return { menu: menu as Extract<EditBarItem, { kind: 'menu' }>, choose };
}
export type TextSource = ReturnType<typeof textSource>;
