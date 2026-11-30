// What the bars shown while editing on the page share: the photo toolbar (CropEditor), the text bar (InlineTextEditor),
// the element bar (ElementEditor, inline) and the Markdown box's bar (EditPopover, compact). Each sits at the bottom
// centre of the canvas (`.item-controls.editing-bar`) and ends in the same Done button.

// Done, the primary button of every bar, with the key that does the same in that bar: ↩, or ⌘↩ where Return belongs
// to the field being edited. The accessible name stays "Done", without the key.
export function DoneButton({ shortcut, disabled, done }: { shortcut: '↩' | '⌘↩'; disabled?: boolean; done: () => void }) {
  return <button type="button" className="primary bar-done" aria-label="Done" title={'Done (' + shortcut + ')'} disabled={disabled} onClick={done}>
    Done <kbd className="bar-shortcut">{shortcut}</kbd></button>;
}

// Escape asks this before it discards text that was typed and not saved, wherever text is typed on the page: in the
// text bar, in a popover or the Markdown box's bar, and in a photo's caption field. Focus moves to Keep Editing, so the
// host must not treat the field's loss of focus as leaving it (which applies typing) while the question is open.
// Escape again keeps editing. Above a bar it is a flyout; `inline` puts it in the flow of a panel that scrolls.
export function DiscardPrompt({ subject, keep, discard, inline = false }: { subject: string; keep: () => void; discard: () => void; inline?: boolean }) {
  return <div className={inline ? 'discard-prompt discard-prompt-inline' : 'discard-prompt inline-text-note'} role="alertdialog" aria-label="Discard changes"
    onKeyDown={(event) => {
      // Return on a button here presses it; it is not the editor's Return, which would apply and close.
      event.stopPropagation();
      if (event.key === 'Escape') { event.preventDefault(); keep(); }
    }}>
    <p>Discard your changes to {subject}?</p>
    <div className="inline-text-actions">
      <button type="button" autoFocus onClick={keep}>Keep Editing</button>
      <button type="button" onClick={discard}>Discard Changes</button>
    </div>
  </div>;
}
