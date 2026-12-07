import { useEffect, useRef, useState, type KeyboardEvent } from 'react';

/**
 * The book's title at the head of the sidebar, renamed in place (#441). The title is the book's own name and syncs
 * with it; the file name is only where it is stored. While renaming a book whose title differs from its file name,
 * the file name is offered, for a title that was never set apart from a Finder rename.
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

  // Set by Escape and by the file-name button, which decide the outcome before the field's blur commits it.
  const chosen = useRef<string | null>(null);

  function finish() {
    const value = (chosen.current ?? draft).trim();
    chosen.current = null;
    setEditing(false);
    // An emptied title keeps the book's name: a book always has one.
    if (value && value !== title) rename(value);
    else setDraft(shown);
  }
  function onKeyDown(event: KeyboardEvent<HTMLInputElement>) {
    if (event.key === 'Enter') { event.preventDefault(); field.current?.blur(); }
    else if (event.key === 'Escape') { event.preventDefault(); chosen.current = title; field.current?.blur(); }
  }
  const offerFileName = editing && fileName !== title.trim();

  return <div className="book-title">
    <input ref={field} className="book-title-field" aria-label="Book title" value={draft} maxLength={200} readOnly={!writable} spellCheck={false}
      title={fileName === shown ? 'Rename book' : 'Rename book · stored as “' + fileName + '.imageflow”'}
      onFocus={(event) => { if (!writable) return; setEditing(true); event.currentTarget.select(); }}
      onChange={(event) => setDraft(event.target.value)} onBlur={() => { if (editing) finish(); }} onKeyDown={onKeyDown} />
    {offerFileName && <button type="button" className="book-title-file" onMouseDown={(event) => event.preventDefault()}
      onClick={() => { chosen.current = fileName; field.current?.blur(); }}>Use file name “{fileName}”</button>}
  </div>;
}
