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
  const { matches, capped } = useMemo(() => findMatches(value, query, { caseSensitive }), [value, query, caseSensitive]);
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
    setRevealed((count) => count + 1);
  };
  // From the selection, so that stepping continues from where the writer clicked as well as from the current match.
  const step = (direction: 1 | -1) => {
    const text = area.current;
    if (!text || !matches.length) return;
    go(matches[matchFrom(matches, direction === 1 ? text.selectionEnd : text.selectionStart, direction)]);
  };
  // A new query or case looks again from the start of the selection: a longer query stays on the match it extends.
  const search = (nextQuery: string, nextCase: boolean) => {
    setQuery(nextQuery); setCaseSensitive(nextCase);
    const found = findMatches(value, nextQuery, { caseSensitive: nextCase }).matches;
    go(found[matchFrom(found, area.current?.selectionStart ?? 0, 1)]);
  };
  const close = () => { setOpen(false); area.current?.focus(); };

  useImperativeHandle(handle, () => ({
    command(command) {
      if (command === 'find' || !query) {
        const text = area.current;
        const selected = text ? value.slice(text.selectionStart, text.selectionEnd) : '';
        // A selected word or phrase is what to look for; a selection over several lines is not.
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
    const text = area.current, copy = mirror.current;
    if (!mirrored || !text || !copy) return;
    const fit = () => {
      copy.style.width = text.clientWidth + 'px'; copy.style.height = text.clientHeight + 'px';
      copy.scrollTop = text.scrollTop;
    };
    fit();
    const observer = new ResizeObserver(fit);
    observer.observe(text);
    const scrolled = () => { copy.scrollTop = text.scrollTop; };
    text.addEventListener('scroll', scrolled);
    return () => { observer.disconnect(); text.removeEventListener('scroll', scrolled); };
  }, [mirrored]);
  // A change of the text can change how far the textarea scrolls.
  useLayoutEffect(() => { if (mirror.current && area.current) mirror.current.scrollTop = area.current.scrollTop; });

  useLayoutEffect(() => {
    const text = area.current, mark = mirror.current?.querySelector<HTMLElement>('mark[data-current]');
    if (!revealed || !text || !mark) return;
    const margin = Math.min(40, text.clientHeight / 4);
    if (mark.offsetTop < text.scrollTop + margin || mark.offsetTop + mark.offsetHeight > text.scrollTop + text.clientHeight - margin) {
      text.scrollTop = Math.max(0, mark.offsetTop - text.clientHeight / 3);
    }
    mirror.current!.scrollTop = text.scrollTop;
  }, [revealed]);

  const parts: ReactNode[] = [];
  if (mirrored) {
    let at = 0;
    matches.forEach((match, position) => {
      parts.push(value.slice(at, match.start));
      parts.push(<mark key={position} data-current={position === index || undefined}>{value.slice(match.start, match.end)}</mark>);
      at = match.end;
    });
    // A final line break ends a line the textarea shows, and so must the mirror.
    parts.push(value.slice(at) + '​');
  }
  const total = matches.length + (capped ? '+' : '');
  const count = !query ? '' : !matches.length ? 'No matches' : index < 0 ? total + ' matches' : (index + 1) + ' of ' + total;
  const fieldKeys = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.key === 'Enter') { event.preventDefault(); step(event.shiftKey ? -1 : 1); }
    else if (event.key === 'Escape') { event.preventDefault(); close(); }
  };
  // Buttons keep the focus in the find field, as in a Mac find bar.
  const keepFocus = (event: { preventDefault(): void }) => event.preventDefault();

  return <>
    {open && <div className="markdown-find" role="search" aria-label="Find in text">
      <input ref={field} aria-label="Find" placeholder="Find" spellCheck={false} value={query}
        onChange={(event) => search(event.target.value, caseSensitive)} onKeyDown={fieldKeys} />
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
        if (open && event.key === 'Escape') { event.preventDefault(); setOpen(false); return; }
        onKeyDown?.(event);
      }} />
    </div>
  </>;
}
