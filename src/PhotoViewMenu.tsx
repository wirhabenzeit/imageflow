import { useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react';
import type { ReactNode } from 'react';
import { ActionMenu, Submenu } from './ActionMenu';
import { commandLabel } from './commands';
import { Icon } from './Icon';
import { defaultPhotoView, lightroomUpdateLabel, photoViewChange, showsProperty, toggleProperty, validPhotoView } from './photo-view';
import { activeProvidersOf } from './source-properties';
import type { PhotoView, PhotoViewCommand } from './photo-view';

const storageKey = 'imageflow.photo-view.v1';
function saved(book: string): PhotoView {
  try { return validPhotoView(JSON.parse(localStorage.getItem(storageKey) ?? '{}')[book]); } catch { return { ...defaultPhotoView }; }
}
export function usePhotoView(book?: string) {
  const [state, setState] = useState(() => ({ book, value: book ? saved(book) : { ...defaultPhotoView } }));
  if (state.book !== book) setState({ book, value: book ? saved(book) : { ...defaultPhotoView } });
  const [custom, setCustom] = useState(false);
  useEffect(() => {
    const refresh = (event: StorageEvent) => { if (book && event.key === storageKey) setState({ book, value: saved(book) }); };
    window.addEventListener('storage', refresh);
    return () => window.removeEventListener('storage', refresh);
  }, [book]);
  function update(patch: Partial<PhotoView>) {
    if (!book) return;
    const value = validPhotoView({ ...state.value, ...patch });
    setState({ book, value });
    try {
      const books = JSON.parse(localStorage.getItem(storageKey) ?? '{}');
      const recent = Object.entries(books).filter(([id]) => id !== book).slice(-49);
      localStorage.setItem(storageKey, JSON.stringify(Object.fromEntries([...recent, [book, value]])));
    } catch { /* View preferences remain usable when storage is unavailable. */ }
  }
  function command(id: PhotoViewCommand) { if (id === 'photos-gap-custom') setCustom(true); else update(photoViewChange(id, state.value)); }
  return { value: state.value, update, command, custom: () => setCustom(true), dialog: custom && <TimeGapDialog minutes={state.value.gapMinutes}
    close={() => setCustom(false)} save={(gapMinutes) => { update({ group: 'gap', gapMinutes }); setCustom(false); }} /> };
}
function TimeGapDialog({ minutes, save, close }: { minutes: number; save: (minutes: number) => void; close: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [value, setValue] = useState(minutes);
  useLayoutEffect(() => { dialog.current?.showModal(); }, []);
  return <dialog ref={dialog} className="time-gap-dialog" aria-label="Group photos by time gap" onCancel={close}>
    <form onSubmit={(event) => { event.preventDefault(); if (value >= 1 && value <= 10080) save(value); }}>
      <label>Start a new group after <input autoFocus type="number" min={1} max={10080} step={1} required value={Number.isFinite(value) ? value : ''}
        onChange={(event) => setValue(event.target.valueAsNumber)} /> minutes</label>
      <div><button type="button" onClick={close}>Cancel</button><button type="submit">Group Photos</button></div>
    </form>
  </dialog>;
}
/**
 * Whether the connected Lightroom Classic plugin is too old to report marks (ADR 0014), as the main process says: asked
 * once per window, then kept up to date as Lightroom connects, quits or loads another plugin.
 */
let lightroomOutdated = false;
let askedOutdated = false;
const outdatedListeners = new Set<() => void>();
function subscribeOutdated(listener: () => void) {
  outdatedListeners.add(listener);
  const api = typeof window !== 'undefined' ? window.imageflow : undefined;
  if (!askedOutdated && api?.lightroomOutdated) {
    askedOutdated = true;
    const set = (outdated: boolean) => { lightroomOutdated = outdated === true; for (const notify of outdatedListeners) notify(); };
    api.onLightroomOutdated(set);
    void api.lightroomOutdated().then(set, () => {});
  }
  return () => { outdatedListeners.delete(listener); };
}
const useLightroomOutdated = () => useSyncExternalStore(subscribeOutdated, () => lightroomOutdated, () => false);

export type PhotoViewControl = { value: PhotoView; update: (patch: Partial<PhotoView>) => void; custom: () => void };
// `providers`: those of the book's photos (bookPhotoProviders); each that declares marks gets a submenu to toggle them.
export function PhotoViewMenu({ view, update, custom, photos = true, providers = [], children }: {
  view: PhotoView; update: (patch: Partial<PhotoView>) => void; custom: () => void; photos?: boolean; providers?: readonly string[]; children?: ReactNode;
}) {
  const outdated = useLightroomOutdated();
  return <ActionMenu className="photo-view-menu" label={<>View <Icon name="chevron" /></>}>
    {children}
    {photos && <>
      {/* The submenus of Assets → Photos in the menu bar, with its labels and order. A popup nests one level, so the time gaps follow
          a disabled heading where the menu bar has a third. */}
      <Submenu label="Sort Photos By">
        {(['capture', 'name', 'import'] as const).map((sort) => <button key={sort} aria-checked={view.sort === sort}
          onClick={() => update({ sort })}>{commandLabel(`photos-sort-${sort}`)}</button>)}
      </Submenu>
      <Submenu label="Group Photos">
        <button aria-checked={view.group === 'none'} onClick={() => update({ group: 'none' })}>{commandLabel('photos-group-none')}</button>
        <button aria-checked={view.group === 'day'} onClick={() => update({ group: 'day' })}>{commandLabel('photos-group-day')}</button>
        <hr />
        <button disabled>By Time Gap</button>
        {([30, 120, 360] as const).map((gapMinutes) => <button key={gapMinutes} aria-checked={view.group === 'gap' && view.gapMinutes === gapMinutes}
          onClick={() => update({ group: 'gap', gapMinutes })}>{commandLabel(`photos-gap-${gapMinutes}`)}</button>)}
        <button onClick={custom}>{commandLabel('photos-gap-custom')}</button>
      </Submenu>
      <hr />
      <button aria-checked={view.showTime} onClick={() => update({ showTime: !view.showTime })}>{commandLabel('photos-show-time')}</button>
    </>}
    {!photos && <>
      <Submenu label="Sort Texts By">
        <button aria-checked={view.textSort === 'name'} onClick={() => update({ textSort: 'name' })}>Name</button>
        <button aria-checked={view.textSort === 'import'} onClick={() => update({ textSort: 'import' })}>Import Order</button>
      </Submenu>
      <hr />
    </>}
    <button aria-checked={view.showSource} onClick={() => update({ showSource: !view.showSource })}>{commandLabel('photos-show-source')}</button>
    {photos && activeProvidersOf(providers).map(({ provider, label, properties }) => <Submenu key={provider} label={label}>
      {properties.map((spec) => <button key={spec.id} aria-checked={showsProperty(view, spec)} onClick={() => update(toggleProperty(view, spec))}>{spec.viewLabel}</button>)}
      {provider === 'lightroom' && outdated && <><hr /><button onClick={() => void window.imageflow?.showSettings('sources')}>{lightroomUpdateLabel}</button></>}
    </Submenu>)}
  </ActionMenu>;
}
