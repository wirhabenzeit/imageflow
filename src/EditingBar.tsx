// What the bars shown while editing on the page share: the photo toolbar (CropEditor), the text bar (InlineTextEditor),
// the element bar (ElementEditor, inline) and the Markdown box's bar (EditPopover, compact). Each sits at the bottom
// centre of the canvas (`.item-controls.editing-bar`) and ends in the same Done button.

// Done, the primary button of every bar, with the key that does the same in that bar: ↩, or ⌘↩ where Return belongs
// to the field being edited. The accessible name stays "Done", without the key.
export function DoneButton({ shortcut, disabled, done }: { shortcut: '↩' | '⌘↩'; disabled?: boolean; done: () => void }) {
  return <button type="button" className="primary bar-done" aria-label="Done" title={'Done (' + shortcut + ')'} disabled={disabled} onClick={done}>
    Done <kbd className="bar-shortcut">{shortcut}</kbd></button>;
}
