import { composingKey } from './editor-keys';
import { useEffect, useImperativeHandle, useLayoutEffect, useMemo, useRef, useState } from 'react';
import type { ComponentProps, KeyboardEvent, ReactNode, Ref } from 'react';
import { Icon } from './Icon';
import { findMatches, matchFrom } from './text-search';
import type { TextMatch } from './text-search';

export type FindCommand = 'find' | 'find-next' | 'find-previous';
export type FindHandle = { command(command: FindCommand): void };
export const isFindCommand = (value: unknown): value is FindCommand => value === 'find' || value === 'find-next' || value === 'find-previous';

/**
 * A textarea with Find: Edit ▸ Find (⌘F) opens a bar above it, Find Next and Previous (⌘G, ⇧⌘G) step through the
 * matches, selecting each in the text. A textarea cannot mark parts of its own text, so a mirror behind it, laid out and
 * scrolled as the textarea is, marks every match; the textarea itself is transparent.
 */
export function FindableTextarea({ handle, value, onKeyDown, ...props }: Omit<ComponentProps<'textarea'>, 'value'> & { value: string; handle: Ref<FindHandle> }) {
  const area = useRef<HTMLTextAreaElement>(null);
  const field = useRef<HTMLInputElement>(null);
  const mirror = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const [caseSensitive, setCaseSensitive] = useState(false);
  // The current match, by where it starts: an edit elsewhere moves the others, not which one is current.
  const [current, setCurrent] = useState(-1);
  // Bumped to focus the find field, and to scroll the current match into view, once the render shows them.
  const [summoned, setSummoned] = useState(0);
  const [revealed, setRevealed] = useState(0);
  // A textarea counts a line break as one character, whatever the file has: its selection is in offsets of this text.
  const text = useMemo(() => value.replace(/\r\n?/g, '\n'), [value]);
  // With the bar closed the text is searched only to step to a match (⌘G), and mirrored only to scroll it into view.
  const [revealing, setRevealing] = useState(false);
  const live = open || revealing;
  const { matches, capped } = useMemo(() => live ? findMatches(text, query, { caseSensitive }) : { matches: [], capped: false },
    [live, text, query, caseSensitive]);
  const index = matches.findIndex(({ start }) => start === current);

  // After an edit moved or removed the current match, the one nearest the cursor is current. Typing must not move the
  // selection, so it is only marked, not selected.
  useEffect(() => {
    if (index >= 0 || !matches.length || !area.current) return;
    setCurrent(matches[matchFrom(matches, area.current.selectionStart, 1)]!.start);
  }, [index, matches]);

  const go = (match: TextMatch | undefined) => {
    if (!match || !area.current) { setCurrent(-1); return; }
    setCurrent(match.start);
    area.current.setSelectionRange(match.start, match.end);
    setRevealed((count) => count + 1); setRevealing(true);
  };
  // From the selection, so that stepping continues from where the writer clicked as well as from the current match.
  const step = (direction: 1 | -1) => {
    const textarea = area.current;
    const found = live ? matches : findMatches(text, query, { caseSensitive }).matches;
    if (!textarea || !found.length) return;
    go(found[matchFrom(found, direction === 1 ? textarea.selectionEnd : textarea.selectionStart, direction)]);
  };
  // A new query or case looks again from the start of the selection: a longer query stays on the match it extends.
  const search = (nextQuery: string, nextCase: boolean) => {
    setQuery(nextQuery); setCaseSensitive(nextCase);
    const found = findMatches(text, nextQuery, { caseSensitive: nextCase }).matches;
    go(found[matchFrom(found, area.current?.selectionStart ?? 0, 1)]);
  };
  const close = () => { setOpen(false); area.current?.focus({ preventScroll: true }); };

  useImperativeHandle(handle, () => ({
    command(command) {
      if (command === 'find' || !query) {
        // A word or phrase selected in the text is what to look for; a selection over several lines is not. ⌘F in the
        // find field only selects the query there.
        const textarea = area.current;
        const selected = textarea && document.activeElement === textarea ? text.slice(textarea.selectionStart, textarea.selectionEnd) : '';
        if (selected && !selected.includes('\n') && selected.length <= 200) search(selected, caseSensitive);
        setOpen(true); setSummoned((count) => count + 1);
      } else step(command === 'find-next' ? 1 : -1);
    },
  }));

  useLayoutEffect(() => {
    if (!summoned) return;
    field.current?.focus(); field.current?.select();
  }, [summoned]);

  // The mirror has the textarea's inner size, which leaves out a scrollbar, and so wraps its lines in the same places.
  const mirrored = !!query && matches.length > 0;
  useLayoutEffect(() => {
    const textarea = area.current, copy = mirror.current;
    if (!mirrored || !textarea || !copy) return;
    const fit = () => {
      copy.style.width = textarea.clientWidth + 'px'; copy.style.height = textarea.clientHeight + 'px';
      copy.scrollTop = textarea.scrollTop;
    };
    fit();
    const observer = new ResizeObserver(fit);
    observer.observe(textarea);
    const scrolled = () => { copy.scrollTop = textarea.scrollTop; };
    textarea.addEventListener('scroll', scrolled);
    return () => { observer.disconnect(); textarea.removeEventListener('scroll', scrolled); };
  }, [mirrored]);
  // A change of the text can change how far the textarea scrolls.
  useLayoutEffect(() => { if (mirror.current && area.current) mirror.current.scrollTop = area.current.scrollTop; });

  useLayoutEffect(() => {
    if (!revealed) return;
    const textarea = area.current, mark = mirror.current?.querySelector<HTMLElement>('mark[data-current]');
    if (textarea && mark) {
      const margin = Math.min(40, textarea.clientHeight / 4);
      if (mark.offsetTop < textarea.scrollTop + margin || mark.offsetTop + mark.offsetHeight > textarea.scrollTop + textarea.clientHeight - margin) {
        textarea.scrollTop = Math.max(0, mark.offsetTop - textarea.clientHeight / 3);
      }
      mirror.current!.scrollTop = textarea.scrollTop;
    }
    setRevealing(false);
  }, [revealed]);

  const parts: ReactNode[] = [];
  if (mirrored) {
    let at = 0;
    matches.forEach((match, position) => {
      parts.push(text.slice(at, match.start));
      parts.push(<mark key={position} data-current={position === index || undefined}>{text.slice(match.start, match.end)}</mark>);
      at = match.end;
    });
    // A final line break ends a line the textarea shows, and so must the mirror.
    parts.push(text.slice(at) + '\u200b');
  }
  const total = matches.length + (capped ? '+' : '');
  const count = !query ? '' : !matches.length ? 'No matches' : index < 0 ? total + ' matches' : (index + 1) + ' of ' + total;
  const findKeys = (event: KeyboardEvent<HTMLDivElement>) => {
    if (composingKey(event.nativeEvent)) return;
    if (event.key === 'Enter' && event.target === field.current) { event.preventDefault(); step(event.shiftKey ? -1 : 1); }
    else if (event.key === 'Escape') { event.preventDefault(); close(); }
  };
  // Buttons keep the focus in the find field, as in a Mac find bar.
  const keepFocus = (event: { preventDefault(): void }) => event.preventDefault();

  return <>
    {open && <div className="markdown-find" role="search" aria-label="Find in text" onKeyDown={findKeys}>
      <input ref={field} aria-label="Find" placeholder="Find" spellCheck={false} value={query}
        onChange={(event) => search(event.target.value, caseSensitive)} />
      <span className="markdown-find-count" role="status" aria-live="polite">{count}</span>
      <button type="button" className={'markdown-find-case' + (caseSensitive ? ' active' : '')} aria-pressed={caseSensitive} aria-label="Match Case" title="Match Case"
        onMouseDown={keepFocus} onClick={() => search(query, !caseSensitive)}>Aa</button>
      <button type="button" aria-label="Previous Match" title="Previous Match (⇧⌘G)" disabled={!matches.length}
        onMouseDown={keepFocus} onClick={() => step(-1)}><Icon name="chevronUp" /></button>
      <button type="button" aria-label="Next Match" title="Next Match (⌘G)" disabled={!matches.length}
        onMouseDown={keepFocus} onClick={() => step(1)}><Icon name="chevron" /></button>
      <button type="button" aria-label="Done" title="Done (Esc)" onMouseDown={keepFocus} onClick={close}><Icon name="close" /></button>
    </div>}
    <div className="markdown-find-text" data-find={open || undefined}>
      {mirrored && <div ref={mirror} className="markdown-find-mirror" aria-hidden="true">{parts}</div>}
      <textarea ref={area} value={value} {...props} onKeyDown={(event) => {
        if (composingKey(event.nativeEvent)) return;
        if (open && event.key === 'Escape') { event.preventDefault(); setOpen(false); return; }
        onKeyDown?.(event);
      }} />
    </div>
  </>;
}
