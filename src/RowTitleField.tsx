import { useRef, useState } from 'react';
import type { SyntheticEvent } from 'react';

/**
 * A book's title, edited in its row of the Start or Sync window (#441): Return or leaving the field renames, Escape keeps
 * the title (`undefined`). The row's own clicks and context menu stay out of the field, so Cut, Copy and Paste work in it.
 */
export function RowTitleField({ title, done }: { title: string; done: (title: string | undefined) => void }) {
  const [draft, setDraft] = useState(title);
  const finished = useRef(false);
  const finish = (value: string | undefined) => { if (finished.current) return; finished.current = true; done(value); };
  const isolate = (event: SyntheticEvent) => event.stopPropagation();
  return <input className="recent-title-field" aria-label="Book title" value={draft} maxLength={200} spellCheck={false} autoFocus
    onFocus={(event) => event.currentTarget.select()} onChange={(event) => setDraft(event.target.value)} onBlur={() => finish(draft)}
    onContextMenu={isolate} onClick={isolate} onDoubleClick={isolate} onPointerDown={isolate}
    onKeyDown={(event) => {
      // The row's context-menu keys belong to the row, not to the field.
      event.stopPropagation();
      // Return that picks an input method's candidate belongs to the input method.
      if (event.nativeEvent.isComposing) return;
      if (event.key === 'Enter') { event.preventDefault(); finish(draft); }
      else if (event.key === 'Escape') { event.preventDefault(); finish(undefined); }
    }} />;
}
