// Parts of the panels that open over the sheet: the popover of a photo box (EditPopover) and the template's editors (ElementEditor).

import { composingKey } from './editor-keys';
import { Icon } from './Icon';

// Escape asks this before it discards what was typed and not saved in a popover of the page. (In the text on the page the app
// asks it.) Focus moves to Keep Editing, so the host must not treat the field's loss of focus as leaving it (which applies typing) while the question is open.
// Escape again keeps editing.
export function DiscardPrompt({ subject, keep, discard }: { subject: string; keep: () => void; discard: () => void }) {
  return <div className="discard-prompt-inline" role="alertdialog" aria-label="Discard changes"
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
