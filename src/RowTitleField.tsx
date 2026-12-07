import { useRef, useState } from 'react';

/** A book's title, edited in its row of the Start or Sync window (#441): Return or leaving the field renames, Escape keeps the title (`undefined`). */
export function RowTitleField({ title, done }: { title: string; done: (title: string | undefined) => void }) {
  const [draft, setDraft] = useState(title);
  const finished = useRef(false);
  const finish = (value: string | undefined) => { if (finished.current) return; finished.current = true; done(value); };
  return <input className="recent-title-field" aria-label="Book title" value={draft} maxLength={200} spellCheck={false} autoFocus
    onFocus={(event) => event.currentTarget.select()} onChange={(event) => setDraft(event.target.value)} onBlur={() => finish(draft)}
    onKeyDown={(event) => {
      if (event.key === 'Enter') { event.preventDefault(); finish(draft); }
      else if (event.key === 'Escape') { event.preventDefault(); finish(undefined); }
      // The row's context-menu keys belong to the row, not to the field.
      event.stopPropagation();
    }} />;
}
