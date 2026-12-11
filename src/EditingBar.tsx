// What the bars shown while editing on the page share: the photo toolbar (CropEditor), the text bar (InlineTextEditor),
// the element bar (ElementEditor, inline) and the Markdown box's bar (EditPopover, compact). Each sits at the bottom
// centre of the canvas (`.item-controls.editing-bar`) and ends in the same Done button.

import { useEffect, useEffectEvent, useRef, useState } from 'react';
import type { ReactNode, RefObject } from 'react';
import { composingKey } from './editor-keys';
import { Icon } from './Icon';

// Done, the primary button of every bar, with the key that does the same in that bar: ↩, or ⌘↩ where Return belongs
// to the field being edited. The accessible name stays "Done", without the key.
export function DoneButton({ shortcut, disabled, done }: { shortcut: '↩' | '⌘↩'; disabled?: boolean; done: () => void }) {
  return <button type="button" className="primary" aria-label="Done" title={'Done (' + shortcut + ')'} disabled={disabled} onClick={done}>
    Done <kbd className="bar-shortcut">{shortcut}</kbd></button>;
}

// Escape asks this before it discards text that was typed and not saved, wherever text is typed on the page: in the
// text bar, in a popover or the Markdown box's bar, and in a photo's caption field. Focus moves to Keep Editing, so the
// host must not treat the field's loss of focus as leaving it (which applies typing) while the question is open.
// Escape again keeps editing. Above a bar it is a flyout; `inline` puts it in the flow of a panel that scrolls.
export function DiscardPrompt({ subject, keep, discard, inline = false }: { subject: string; keep: () => void; discard: () => void; inline?: boolean }) {
  return <div className={inline ? 'discard-prompt-inline' : 'bar-flyout inline-text-note'} role="alertdialog" aria-label="Discard changes"
    onKeyDown={(event) => {
      // Return on a button here presses it; it is not the editor's Return, which would apply and close.
      event.stopPropagation();
      if (event.key === 'Escape' && !composingKey(event.nativeEvent)) { event.preventDefault(); keep(); }
    }}>
    <p>Discard your changes to {subject}?</p>
    <div className="inline-text-actions">
      <button type="button" autoFocus onClick={keep}>Keep Editing</button>
      <button type="button" onClick={discard}>Discard Changes</button>
    </div>
  </div>;
}

// The × that closes a panel or a flyout. `label` says what it closes where several are on screen.
export function CloseButton({ label = 'Close', title = 'Close', disabled, close }: { label?: string; title?: string; disabled?: boolean; close: () => void }) {
  return <button type="button" className="ep-close" aria-label={label} title={title} disabled={disabled} onClick={close}><Icon name="close" /></button>;
}

// Listen above the editor even if focus has left a flyout (e.g. a list button became disabled).
// Only Escape returns focus to the trigger. A pointer press must reach the control the user chose.
export function useBarFlyout(open: boolean, holder: RefObject<HTMLElement | null>, dismiss: (escape: boolean) => void, typing?: () => boolean) {
  const close = useEffectEvent(dismiss);
  const pending = useEffectEvent(() => typing?.());
  useEffect(() => {
    if (!open) return;
    const question = (target: EventTarget | null) => target instanceof Element && !!target.closest('[role="alertdialog"]');
    const outside = (event: PointerEvent) => {
      if (!holder.current?.contains(event.target as Node) && !question(event.target)) close(false);
    };
    const escape = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || event.defaultPrevented || composingKey(event) || question(event.target)) return;
      // A nested list handles its own Escape first. Unsaved typing belongs to the editor's discard prompt.
      if (holder.current?.querySelector(':scope [role="dialog"] [role="dialog"]') || pending()) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      close(true);
    };
    document.addEventListener('pointerdown', outside, true);
    window.addEventListener('keydown', escape, true);
    return () => { document.removeEventListener('pointerdown', outside, true); window.removeEventListener('keydown', escape, true); };
  }, [open, holder]);
}

// The controls that do not fit a bar's row, in a flyout above it, opened from a cog. Escape or a click outside closes
// the flyout, not the editor around it, and Escape returns focus to the cog. A value being typed in it applies first,
// as on leaving its field, because the field goes away with the flyout. Where the host asks before Escape discards
// typing (`typing` says there is some), Escape is left to the host and the flyout stays open for the answer.
export function OverflowFlyout({ label, typing, children }: { label: string; typing?: () => boolean; children: ReactNode }) {
  const [open, setOpen] = useState(false);
  const holder = useRef<HTMLDivElement>(null);
  const panel = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  const leave = () => { if (document.activeElement instanceof HTMLElement && panel.current?.contains(document.activeElement)) document.activeElement.blur(); };
  useEffect(() => {
    if (!open) return;
    panel.current?.querySelector<HTMLElement>(':is(input, select, textarea, button):not(:disabled)')?.focus({ preventScroll: true });
  }, [open]);
  useBarFlyout(open, holder, (escape) => {
    leave();
    setOpen(false);
    if (escape) trigger.current?.focus({ preventScroll: true });
  }, typing);
  return <div ref={holder} className="bar-overflow">
    <button ref={trigger} type="button" className="bar-overflow-trigger" aria-haspopup="dialog" aria-expanded={open} aria-label={label} title={label}
      onClick={() => { if (open) leave(); setOpen(!open); }}><Icon name="cog" size={16} /></button>
    {open && <div ref={panel} className="bar-flyout bar-overflow-panel" role="dialog" aria-label={label}>{children}</div>}
  </div>;
}
