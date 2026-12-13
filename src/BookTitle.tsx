import { useEffect, useRef, useState, type KeyboardEvent } from 'react';

/**
 * The book's title at the head of the sidebar, renamed in place (#441). The title is the book's own name and syncs
 * with it; the file name is only where it is stored. While renaming a book whose title differs from its file name,
 * the file name is offered, for a title that was never set apart from a Finder rename.
 *
 * The field stays one element while the book cannot be edited, such as during a reload after a template edit: it
 * turns read-only, so the sidebar does not move, and a rename under way keeps its focus, its draft and the file-name
 * row (disabled) and goes on once the book can be edited again. A read-only field that is not being renamed takes no
 * focus, which leaves the canvas's keys alone.
 */
export function BookTitle({ title, fileName, writable, rename }: {
  title: string; fileName: string; writable: boolean; rename: (title: string) => void;
}) {
  const shown = title.trim() || fileName;
  const [draft, setDraft] = useState(shown);
  const [editing, setEditing] = useState(false);
  const field = useRef<HTMLInputElement>(null);
  // A title changed elsewhere (Undo, sync, an agent) replaces the field's text unless it is being edited.
  useEffect(() => { if (!editing) setDraft(shown); }, [shown, editing]);
  // How the edit ends, decided before the field's blur ends it: Escape cancels, the file-name button names it. Set
  // only while the field has focus and cleared when it gains it, so an outcome never outlives the edit it was for.
  const outcome = useRef<{ cancel: true } | { title: string } | null>(null);

  const stored = fileName === shown ? undefined : 'Stored as “' + fileName + '.imageflow”';

  function finish() {
    const ending = outcome.current;
    outcome.current = null;
    setEditing(false);
    const value = ending && 'cancel' in ending ? '' : (ending?.title ?? draft).trim();
    // An emptied title keeps the book's name: a book always has one. An edit that ends while the book cannot be
    // edited is dropped, not saved later.
    if (writable && value && value !== title) rename(value);
    else setDraft(shown);
  }
  function onKeyDown(event: KeyboardEvent<HTMLInputElement>) {
    // Return that picks an input method's candidate belongs to the input method.
    if (event.nativeEvent.isComposing) return;
    if (event.key === 'Enter') { event.preventDefault(); field.current?.blur(); }
    else if (event.key === 'Escape') { event.preventDefault(); outcome.current = { cancel: true }; field.current?.blur(); }
  }
  const offerFileName = editing && fileName !== title.trim();

  return <div className="book-title">
    <input ref={field} className="book-title-field" aria-label="Book title" value={draft} maxLength={200} spellCheck={false}
      readOnly={!writable} tabIndex={writable || editing ? undefined : -1}
      title={writable ? (stored ? 'Rename book · stored as “' + fileName + '.imageflow”' : 'Rename book') : stored}
      onMouseDown={(event) => { if (!writable && !editing) event.preventDefault(); }}
      onFocus={(event) => {
        if (!writable && !editing) { event.currentTarget.blur(); return; }
        outcome.current = null;
        if (!editing) { setEditing(true); event.currentTarget.select(); }
      }}
      onChange={(event) => setDraft(event.target.value)} onBlur={() => { if (editing) finish(); }} onKeyDown={onKeyDown} />
    {offerFileName && <button type="button" className="book-title-file" disabled={!writable} onMouseDown={(event) => event.preventDefault()}
      onClick={() => {
        // The field ends the edit as it loses focus. Without focus there is no edit for this to end.
        if (document.activeElement !== field.current) { setEditing(false); setDraft(shown); return; }
        outcome.current = { title: fileName }; field.current?.blur();
      }}>Use file name “{fileName}”</button>}
  </div>;
}
