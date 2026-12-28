import { appliesOnReturn, composingKey } from './editor-keys';
import { useEffect, useId, useRef, useState } from 'react';
import { CloseButton, DiscardPrompt } from './EditingBar';
import type { EditOperation, ProjectSummary } from './desktop';
import type { SourceUsage } from './editing';
import type { Edit } from './Inspector';
import { captionSwitch, resolveValue } from './parameters';
import type { Parameters } from './parameters';
import type { ProjectFiles, SpreadState } from './project';
import { photoName } from './source-locations';

// Editing a placed photo's caption where the photo is (UI-014). The caption is the photo's own, stored with it and shown
// wherever it is placed; whether a box prints it is the template's, through a yes/no box parameter that may say so.

/** What a photo box needs to edit the caption of its photo. */
export type CaptionEditing = { edit: (change: Edit, notice?: string) => void; usage: SourceUsage };

export { captionSwitch };

type CaptionBoxes = { boxes: Record<string, { type?: string; parameters?: Parameters }> };
type CaptionLayouts = { spreads: Record<string, CaptionBoxes>; coverLayouts?: Record<string, CaptionBoxes> };

/**
 * Whether a template says which photo boxes print captions: it does once any photo box, spread or cover, declares
 * `shows: 'caption'`. The same declaration on a text box says nothing about photos.
 */
export const declaresCaptionBoxes = (template: CaptionLayouts | undefined) => !!template &&
  [...Object.values(template.spreads), ...Object.values(template.coverLayouts ?? {})]
    .some(({ boxes }) => Object.values(boxes).some(({ type, parameters }) => type !== 'markdown' && captionSwitch(parameters) !== undefined));

/**
 * Whether a photo box prints its photo's caption (UI-017): true or false in a template that says so for its boxes
 * (`declaresCaptionBoxes`), and undefined in one that never does, where any box may print it.
 */
export const printsCaption = (declared: boolean, parameters: Parameters | undefined) =>
  declared ? captionSwitch(parameters) !== undefined : undefined;

const shownCaption = (files: Pick<ProjectSummary, 'photoIndex' | 'photoProvided'>, photo: string) =>
  files.photoIndex[photo]?.caption ?? files.photoProvided?.[photo]?.caption ?? '';

/**
 * Saves a caption. The first caption of a photo switches on the box it was entered at, as a switch that is off prints
 * nothing; changing one that was there leaves a switch the user turned off alone. `find` is the box as it is when the
 * edit applies, or undefined when it no longer holds the photo. The change writes what it did to `operations`, as commands, with `address` for
 * the box.
 */
export function captionEdit(summary: Pick<ProjectSummary, 'photoIndex' | 'photoProvided'>, photo: string, value: string,
  toggle?: { parameters: Parameters; find: (files: ProjectFiles) => SpreadState['boxes'][string] | undefined; address?: Record<string, unknown> },
  operations: EditOperation[] = []): Edit {
  const first = !shownCaption(summary, photo).trim() && !!value.trim();
  return (files) => {
    const entry = files.photoIndex[photo];
    if (!entry) return;
    entry.caption = value;
    operations.splice(0, operations.length, { op: 'set_photo_metadata', photo, values: { caption: value } });
    const key = captionSwitch(toggle?.parameters);
    const box = first && key !== undefined ? toggle!.find(files) : undefined;
    if (box && box.photo === photo && resolveValue(toggle!.parameters[key!], box.params[key!]) !== true) {
      box.params[key!] = true;
      operations.push({ op: 'set_parameter', scope: 'box', ...toggle!.address, key: key!, value: true });
    }
  };
}

// The caption as typed, saved on leaving the field, on ⌘Return, and when the field goes away, such as when a click
// elsewhere deselects the photo; Escape keeps the saved caption, after asking when one was typed.
// `printed` is false at a box whose layout never prints the caption (`printsCaption`); the field says so, as a caption
// typed there changes nothing on this page.
// `typing` is told when typing begins, for a host that has to know which caption was shown then.
export function CaptionField({ summary, photo, label = 'Caption', usage, save, typing, autoFocus = false, done, printed }: {
  summary: ProjectSummary; photo: string; label?: string; usage: SourceUsage; save: (caption: string) => void; autoFocus?: boolean; done?: () => void;
  printed?: boolean; typing?: () => void;
}) {
  const id = useId();
  const saved = summary.photoIndex[photo]?.caption ?? '';
  const provided = summary.photoProvided?.[photo]?.caption;
  const [draft, setDraft] = useState<string>();
  // Read when the field goes away, after its last render.
  const typed = useRef<string>(undefined);
  const live = useRef({ saved, save });
  live.current = { saved, save };
  const type = (value: string | undefined) => {
    if (value !== undefined && typed.current === undefined) typing?.();
    typed.current = value;
    setDraft(value);
  };
  // Escape asks before it takes back a caption that was typed (DiscardPrompt). While it asks, the field losing focus to
  // the question does not save (`held`); the field going away still does.
  const field = useRef<HTMLTextAreaElement>(null);
  const [asking, setAsking] = useState(false);
  const held = useRef(false);
  const answer = (keep: boolean) => {
    held.current = false;
    setAsking(false);
    if (!keep) type(undefined);
    if (!keep && done) done(); else field.current?.focus({ preventScroll: true });
  };
  const commit = () => {
    if (held.current) return;
    const value = typed.current;
    typed.current = undefined;
    if (value !== undefined && value !== live.current.saved) live.current.save(value);
  };
  useEffect(() => { if (typed.current === undefined) setDraft(undefined); }, [saved]);
  useEffect(() => () => { held.current = false; commit(); }, []);
  const places = usage.photo[photo]?.length ?? 0;
  return <div className="field caption-field">
    <label className="field-name" htmlFor={id}>{label}</label>
    <textarea ref={field} id={id} rows={3} value={draft ?? saved} placeholder={provided} aria-label={'Caption of ' + photoName(summary, photo)}
      data-autofocus={autoFocus || undefined} onFocus={autoFocus ? (event) => event.target.select() : undefined}
      onChange={(event) => { held.current = false; setAsking(false); type(event.target.value); }} onBlur={commit}
      onKeyDown={(event) => {
        if (composingKey(event.nativeEvent)) return;
        if (event.key === 'Escape') {
          // Escape again keeps editing, from the field as from the question.
          if (asking) { event.preventDefault(); event.stopPropagation(); answer(true); return; }
          // With nothing typed, Escape is left to the panel or editor around the field, which closes.
          if (typed.current === undefined || typed.current === live.current.saved) { type(undefined); return; }
          event.preventDefault();
          event.stopPropagation();
          held.current = true;
          setAsking(true);
        }
        // ⌘Return saves; it closes the caption's own panel, or is left to the editor around the field, which closes then.
        else if (appliesOnReturn(event, true)) {
          commit();
          if (done) { event.preventDefault(); event.stopPropagation(); done(); }
        }
        else if (event.key === 'Enter') event.stopPropagation();
      }} />
    {asking && <DiscardPrompt inline subject="Caption" keep={() => answer(true)} discard={() => answer(false)} />}
    {printed === false && <small className="field-description caption-not-printed">This layout doesn’t print captions.</small>}
    <small className="field-description">{places > 1 ? 'Belongs to the photo, also in the ' + (places - 1) + (places === 2 ? ' other place' : ' other places') + ' it is placed.' : 'Belongs to the photo, wherever it is placed.'}</small>
  </div>;
}

// The panel of the crop toolbar's Caption… button (`CropBar`), beside the box's own settings such as Show caption. At a
// box that doesn't print captions (`printed` false) there is no button, as a caption typed there looks like a failed edit
// (UI-017); Edit Caption… still opens the panel, which says so.
export function CaptionPanel({ summary, photo, usage, save, typing, printed, hide }: {
  summary: ProjectSummary; photo: string; usage: SourceUsage; save: (caption: string) => void; typing?: () => void; printed?: boolean; hide: () => void;
}) {
  // The toolbar's part that holds the button and this panel.
  const root = useRef<HTMLElement | null>(null);
  // Focus goes back to Caption…, or, at a box without one, to the toolbar's first other control, as the panel goes away.
  const close = () => {
    const own = root.current?.querySelector<HTMLElement>('button[aria-expanded]');
    const other = [...root.current?.parentElement?.querySelectorAll<HTMLElement>('button:not(:disabled)') ?? []].find((button) => !root.current!.contains(button));
    hide();
    (own ?? other)?.focus({ preventScroll: true });
  };
  useEffect(() => {
    root.current?.querySelector('textarea')?.focus({ preventScroll: true });
    const outside = (event: PointerEvent) => { if (!root.current?.contains(event.target as Node)) hide(); };
    // After the field's own handler, which keeps Escape to itself while there is typing to ask about. While the field
    // asks, Escape from anywhere else in the panel keeps editing too: closing would save the caption being asked about.
    const keys = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || composingKey(event)) return;
      event.preventDefault();
      event.stopPropagation();
      const keep = root.current?.querySelector<HTMLElement>('[role="alertdialog"] button');
      if (keep) keep.click(); else close();
    };
    document.addEventListener('pointerdown', outside, true);
    document.addEventListener('keydown', keys);
    return () => { document.removeEventListener('pointerdown', outside, true); document.removeEventListener('keydown', keys); };
  }, []);
  return <div ref={(node) => { root.current = node?.parentElement ?? null; }} className="bar-flyout crop-action-panel" role="dialog" aria-label="Photo caption">
    <header><strong>Caption</strong><CloseButton label="Close caption" close={close} /></header>
    <CaptionField key={photo} summary={summary} photo={photo} usage={usage} save={save} typing={typing} autoFocus done={close} label="Text" printed={printed} />
  </div>;
}
