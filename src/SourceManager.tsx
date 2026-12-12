import { WindowToolbar, WindowFooter, WindowSearch } from './WindowChrome';
import { awayBadge, unreadableHelp } from './away-originals';
import { EditMarkdown, NewMarkdown } from './MarkdownActions';
import { Fragment, useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import type { DesktopApi, LeftoverFile, ProjectSummary, SourceAction } from './desktop';
import { formatStorage } from './sync-storage-text';
import { PhotoViewMenu } from './PhotoViewMenu';
import type { PhotoViewControl } from './PhotoViewMenu';
import { photoGroups, photoDate, captureLabel, shownMarks } from './photo-view';
import { SourceBadge, sourceOrigin } from './SourceBadge';
import { SourceMarks } from './SourceMarks';
import { bookPhotoMarks, bookPhotoProviders } from './source-properties';
import { TaskStatus, taskProgress } from './TaskStatus';
import type { TaskProgress } from './desktop';
import { sourceList } from './source-items';
import { sourceAction } from './source-action';
import { optionDropMode, outOfDateNote, sourceEntries, sourceFile, sourceFolderName, sourceProvider, sourceReach } from './source-locations';
import { useListSelection } from './list-selection';
import { fileExtensionMime, fileMime, photoMime, textMime } from './source-items';
import type { SourceRef } from './source-items';
import type { ImportMode, SourceKind, SourceRepair } from './source-locations';
import { useFileDropMode } from './drop-mode';
import { assetMenu, assetMenuState, assetActions } from './asset-menu';
import { asideText, assetPageLabels, assetUsage, shownAssetUsage } from './asset-usage';
import { Choice, FilterChips, FilterPopover, chipItems } from './PhotoFilter';
import type { ChipItem } from './PhotoFilter';
import { fitFilter, orderedSources, shownProviders } from './photo-filter';
import { photoFilterPredicate } from './source-properties';
import type { PhotoFilter } from './source-properties';
import { Icon } from './Icon';
import { fileExtension, useFileIcons } from './file-icons';

// The Assets window shows photo thumbnails. Embedded in a book window's bottom panel it is a plain list: the
// panel's tab buttons share its toolbar, every asset shows its system document icon, and dragging an asset
// starts an in-app drag onto a page rather than a file drag to Finder.
const Glyph = ({ kind }: { kind: SourceKind }) => <span aria-hidden="true">{kind === 'photo' ? '▧' : kind === 'markdown' ? 'Aa' : '▤'}</span>;
const DocumentIcon = ({ src, kind }: { src?: string; kind: SourceKind }) => src ? <img src={src} alt="" draggable={false} /> : <Glyph kind={kind} />;

export function SourceManager({ view, api, summary, adopt, disabled = false, quickLook, embedded = false, tabs, importFiles, fileTypes = [], readOnly = false }: {
  view: PhotoViewControl; api: DesktopApi; summary: ProjectSummary; adopt: (summary: ProjectSummary) => void; disabled?: boolean; quickLook?: (source: SourceRef, shown?: readonly string[]) => void;
  embedded?: boolean; tabs?: ReactNode;
  // Imports dropped files, or asks for files to import when none are given. The book window routes this through its own
  // import queue; the Assets window leaves it unset and imports through the asset actions. Files dropped with Option
  // held come with the other mode than the book's.
  importFiles?: (files?: File[], mode?: ImportMode) => void;
  // Embedded in a book window the list holds only files, and importing takes these extensions.
  fileTypes?: string[];
  // A book window that cannot change its book: nothing can be imported, as in its Photos and Texts tabs.
  readOnly?: boolean;
}) {
  const [busy, setBusy] = useState(false);
  // What a long action of this window reports while it runs, such as Copy into Book rendering Lightroom originals.
  const [progress, setProgress] = useState<TaskProgress>();
  const busyRef = useRef(false);
  const shownEntries = useRef<{ kind: string; id: string }[]>([]);
  useEffect(() => api.onProgress((value) => { if (busyRef.current) { const task = taskProgress(value); setProgress(task.text ? task : undefined); } }), [api]);
  const mounted = useRef(true);
  useEffect(() => { mounted.current = true; return () => { mounted.current = false; }; }, []);
  const [error, setError] = useState<{ message: string; code?: string }>();
  const [notice, setNotice] = useState('');
  // The asset whose name is being edited in its row (Rename…).
  const [renaming, setRenaming] = useState<string>();
  // The window's own filter (ADR 0014, section 5), not the strip's: placement, Source pills and the providers' marks as
  // there, and Kind and Needs attention, which only this list has.
  const [filter, setFilter] = useState<PhotoFilter>({});
  const [kind, setKind] = useState('all');
  const [attention, setAttention] = useState(false);
  const [search, setSearch] = useState('');
  const raw = sourceEntries(summary);
  // The bottom panel's Assets tab holds the files of file parameters; photos and texts have their own tabs there.
  const entries = embedded ? raw.filter((entry) => entry.kind === 'file')
    : [...sourceList(summary, 'photo', view.value).map(({ id }) => raw.find((entry) => entry.kind === 'photo' && entry.id === id)!), ...raw.filter((entry) => entry.kind !== 'photo')];
  const shownUsage = shownAssetUsage(summary);
  // A file counts as used wherever it is assigned, as Remove from Book asks about it; content set aside is not placed (UI-016).
  const usage = { ...shownUsage, file: assetUsage(summary, assetPageLabels(summary)).file };
  const aside = (entry: typeof entries[number]) => entry.kind === 'file' ? undefined : asideText(shownUsage.aside?.[entry.kind === 'markdown' ? 'text' : 'photo'][entry.id]);
  const documentIcon = useFileIcons(embedded ? entries.map((entry) => fileExtension(entry.name)) : []);
  const placements = (entry: typeof entries[number]) => usage[entry.kind === 'markdown' ? 'text' : entry.kind][entry.id] ?? [];
  const unavailable = (key: string) => !!summary.sources?.[key] && summary.sources[key].state !== 'available';
  const linked = entries.filter((entry) => sourceReach(entry) !== 'book').length;
  // Locate Folder… finds files; a photo of an app that is not running is brought back by opening the app instead.
  const offers = (key: string, repair: SourceRepair) => unavailable(key) && (summary.sources![key].repairs ?? ['locate', 'locate-folder']).includes(repair);
  const missing = entries.filter((entry) => offers(entry.key, 'locate-folder')).length;
  const launchable = entries.filter((entry) => offers(entry.key, 'launch'));
  const allowable = entries.filter((entry) => offers(entry.key, 'allow'));
  // Photos edited in Lightroom of which it has no preview as they are now; a request takes up to 1000 assets.
  const outOfDate = entries.filter((entry) => summary.sources?.[entry.key]?.outOfDate).slice(0, 1000);
  const loading = entries.filter((entry) => summary.sources?.[entry.key]?.pending).length;
  async function act(request: SourceAction) {
    setBusy(true); busyRef.current = true; setProgress(undefined); setError(undefined); setNotice('');
    try {
      const result = await sourceAction(api, request, () => mounted.current);
      if (!result) return;
      if ('error' in result) setError({ message: result.error, code: result.code });
      else { adopt(result.value.summary); setNotice(result.value.message ?? ''); }
    } catch (error) { setError({ message: error instanceof Error ? error.message : 'Could not update assets.' }); }
    finally { setBusy(false); busyRef.current = false; setProgress(undefined); }
  }
  // Files of the package the book no longer uses (UI-010), looked for again with each revision and when the window comes back.
  const [leftovers, setLeftovers] = useState<LeftoverFile[]>([]);
  const [leftoversOpen, setLeftoversOpen] = useState(false);
  const [kept, setKept] = useState<readonly string[]>([]);
  useEffect(() => {
    if (embedded || busy) return;
    let current = true;
    const look = () => void api.leftoverFiles().then((result) => { if (current && 'value' in result) setLeftovers(result.value); }).catch(() => {});
    look();
    window.addEventListener('focus', look);
    return () => { current = false; window.removeEventListener('focus', look); };
  }, [api, embedded, busy, summary.id]);
  const leaving = leftovers.filter(({ path }) => !kept.includes(path));
  const bytes = (files: LeftoverFile[]) => formatStorage(files.reduce((sum, { size }) => sum + size, 0));
  const fileDrop = useFileDropMode(summary.project.importMode);
  const bring = (files?: File[], mode?: ImportMode) => {
    if (importFiles) importFiles(files, mode);
    else void act({ action: 'import', paths: files && api.pathsForFiles(files), mode });
  };
  // Quick Look steps through the list as it is filtered here: the IDs of the shown assets of the opened one's kind.
  const look = (item: { kind: string; id: string }) => quickLook?.({ kind: item.kind === 'photo' ? 'photo' : 'text', id: item.id },
    shownEntries.current.filter((entry) => entry.kind === item.kind).map(({ id }) => id));
  async function menu(keys: string[], anchor?: HTMLElement) {
    if (busy || disabled || !keys.length) return;
    const rect = anchor?.getBoundingClientRect();
    const result = await api.showContextMenu(assetMenu(summary, keys, true), assetMenuState(busy || disabled),
      rect && { x: Math.round(rect.left), y: Math.round(rect.bottom) });
    if (!result) return;
    if (result.command === 'asset-preview') {
      const item = sourceEntries(summary).find(({ key }) => key === keys[0]);
      if (item?.kind === 'file') await act({ action: 'preview', keys });
      else if (item) look(item);
    } else if (result.command === 'asset-rename') setRenaming(keys[0]);
    else if (result.command === 'asset-jump') await act({ action: 'jump', spread: result.value });
    else if (result.command in assetActions) await act({ action: assetActions[result.command as keyof typeof assetActions], keys });
  }
  const locked = busy || disabled;
  // The Source pills are the sources of the list's assets; a source that left the book loses its pill and, for a
  // provider, its filters (fitFilter). The marks' sections are there while the list can hold photos.
  const sources = orderedSources(entries.map(sourceProvider));
  const fitted = fitFilter(filter, sources);
  useEffect(() => { if (fitted !== filter) setFilter(fitted); }, [fitted]);
  const photoSources = kind === 'all' || kind === 'photo' ? orderedSources(entries.filter((entry) => entry.kind === 'photo').map(sourceProvider)) : [];
  // The pills are the sources of what the chosen Kind lists: texts and files are never a provider's, and a book whose
  // photos are all one provider's is not mixed for its photos. A pill of a source the Kind does not list rests, like
  // a provider's filters while its pill is off: kept, and in effect again when the Kind lists it.
  const pillSources = kind === 'all' ? sources : orderedSources(entries.filter((entry) => entry.kind === kind).map(sourceProvider));
  const inEffect: typeof fitted = { ...fitted, sources: pillSources.length < 2 ? [] : (fitted.sources ?? []).filter((source) => pillSources.includes(source)) };
  const passes = photoFilterPredicate(inEffect);
  const shown = entries.filter((entry) => (kind === 'all' || kind === entry.kind) &&
    passes({ provider: sourceProvider(entry), extra: entry.kind === 'photo' ? summary.photoExtra?.[entry.id] : undefined, used: !!placements(entry).length }) &&
    (!attention || (unavailable(entry.key) && !summary.sources?.[entry.key]?.pending) || summary.sources?.[entry.key]?.outOfDate) &&
    entry.name.toLocaleLowerCase().includes(search.toLocaleLowerCase()));
  shownEntries.current = shown;
  const kinds = { photo: 'Photos', markdown: 'Markdown', file: 'Files' } as const;
  const chips: ChipItem[] = [
    ...(kind !== 'all' ? [{ key: 'kind', label: kinds[kind as keyof typeof kinds], title: 'Only ' + kinds[kind as keyof typeof kinds].toLowerCase() + (kind === 'markdown' ? ' texts' : ''), remove: () => setKind('all') }] : []),
    ...chipItems(inEffect, (next) => setFilter({ ...next, sources: fitted.sources }), shownProviders(inEffect, photoSources), 'assets').map((chip) =>
      chip.key === 'sources' ? { ...chip, remove: () => setFilter({ ...fitted, sources: (fitted.sources ?? []).filter((source) => !pillSources.includes(source)) }) } : chip),
    ...(attention ? [{ key: 'attention', label: 'Needs attention', title: 'Only assets that need attention', remove: () => setAttention(false) }] : []),
  ];
  const groups = photoGroups(summary, shown.filter((entry) => entry.kind === 'photo').map(({ id }) => id), view.value);
  const headers = new Map(groups.filter((group) => group.label).map((group) => [group.ids[0], group]));
  const list = useListSelection(shown.map(({ key }) => key), (key) => entries.find((entry) => entry.key === key)!.name);
  const focusKey = shown.find(item => item.key === list.focused)?.key ?? shown[0]?.key;
  const chosen = entries.filter(({ key }) => list.selected.includes(key));
  // Copy into Book takes whatever the package does not own: a linked file is copied, a photo without a file is
  // materialized by its provider first (as in asset-menu.ts).
  const copyable = (entry: typeof entries[number]) => sourceReach(entry) !== 'book';
  const copyCount = chosen.filter(copyable).length;
  // With nothing selected, the buttons act on every asset of the list; the embedded list holds only files.
  const everyKey = embedded ? (keep: (entry: typeof entries[number]) => boolean) => entries.filter(keep).map(({ key }) => key) : () => undefined;
  const copyKeys = chosen.length ? chosen.filter(copyable).map(({ key }) => key) : everyKey(copyable);
  const preview = () => {
    const item = entries.find(({ key }) => key === list.selected[0]);
    if (item?.kind === 'file') void act({ action: 'preview', key: item.key });
    else if (item) look(item);
  };
  const Toolbar = embedded ? 'header' : WindowToolbar;
  const Footer = embedded ? 'footer' : WindowFooter;
  return <section className={embedded ? 'sources source-manager source-manager-embedded' : 'source-manager'} aria-label="Assets" aria-busy={busy || disabled}
    onDragOver={(event) => { if (event.dataTransfer.types.includes('Files')) { event.preventDefault(); if (!locked) fileDrop.over(event); } }}
    onDrop={(event) => { if (!event.dataTransfer.types.includes('Files')) return; event.preventDefault(); fileDrop.done(); if (!locked) bring([...event.dataTransfer.files], optionDropMode(event, summary.project.importMode)); }}>
    {fileDrop.hint}
    <Toolbar className={embedded ? 'sources-bar asset-toolbar' : 'asset-toolbar'}>
      {tabs}
      <WindowSearch label="Search assets" value={search} onChange={setSearch} />
      {/* At the top of the Assets window the popover opens downwards; in the bottom panel upwards, as the strip's. The
          bottom panel's list holds only files, so it has no Kind. */}
      <FilterPopover filter={fitted} change={setFilter} sources={pillSources} providers={photoSources} noun="assets" direction={embedded ? 'up' : 'down'}
        extraActive={kind !== 'all' || attention} clearExtra={() => { setKind('all'); setAttention(false); }}
        lead={!embedded && <section className="pf-section" aria-label="Kind"><h3 className="pf-heading">Kind</h3>
          <Choice label="Kind" value={kind} options={[['all', 'All'], ['photo', 'Photos'], ['markdown', 'Markdown'], ['file', 'Files']]} choose={setKind} /></section>}
        tail={<section className="pf-section" aria-label="Needs attention">
          <label className="pc-switch pf-toggle"><input type="checkbox" checked={attention} onChange={(event) => setAttention(event.target.checked)} />Needs attention only</label>
          <p className="pf-note">Unavailable, or out of date in its source.</p></section>} />
      {!embedded && <PhotoViewMenu view={view.value} update={view.update} custom={view.custom} providers={bookPhotoProviders(summary)} />}
      {!embedded && <NewMarkdown api={api} disabled={locked} />}
      <button type="button" className="source-import" disabled={locked || readOnly || (embedded && !fileTypes.length)} onClick={() => bring()}
        title={embedded ? fileTypes.length ? 'Import ' + fileTypes.join(', ') + ' files' : 'This template has no file parameters' : 'Import photos, texts and files for the template\'s file parameters'}>Import…</button>
    </Toolbar>
    <FilterChips chips={chips} className="filter-chips asset-filter-tokens" />
    <div className="source-manager-list" data-show-source={view.value.showSource || undefined} role="listbox" aria-label="Assets" aria-multiselectable="true" onKeyDown={(event) => {
      if (event.key === ' ') { event.preventDefault(); preview(); }
      else if (event.key === 'Backspace' || event.key === 'Delete') { event.preventDefault(); if (!locked && list.selected.length) void act({ action: 'remove', keys: list.selected }); }
      else if (event.key === 'ContextMenu' || (event.shiftKey && event.key === 'F10')) { event.preventDefault(); void menu(list.selected, event.target as HTMLElement); }
      else if (event.key === 'Enter' && !locked && list.selected.length) void act({ action: 'reveal', keys: list.selected });
      else list.key(event);
    }}>
      {shown.map((entry) => {
        const status = summary.sources?.[entry.key];
        const problem = unavailable(entry.key);
        // A text or file shown from its copy in the book has its content here: it is placed, read and, for a text, asked
        // to be edited (which offers Copy into Book), though there is no original to show in Finder (ADR 0015).
        const absent = problem && status?.away !== 'mirror';
        const badge = status?.pending ? 'Loading preview' : problem ? status?.away ? awayBadge[status.away] : status?.state === 'unapproved' ? 'Locate to approve' : status?.state === 'missing' ? 'Missing'
          : status?.state === 'denied' ? 'Access denied' : status?.state === 'offline' ? 'Offline' : status?.state === 'needs-sign-in' ? 'Sign in needed' : 'Unavailable' : status?.outOfDate ? 'Out of date' : undefined;
        const file = sourceFile(entry);
        const group = entry.kind === 'photo' ? headers.get(entry.id) : undefined;
        return <Fragment key={entry.key}>
          {group && <button className="asset-group-heading" onClick={() => list.setSelection(group.ids.map((id) => 'photo:' + id))}>
            {group.label} · {group.ids.length === group.total ? group.total : group.ids.length + ' of ' + group.total}</button>}
          <div role="option" aria-selected={list.selected.includes(entry.key)} key={entry.key} data-source={entry.key} data-list-id={entry.key}
          className="asset-row" tabIndex={focusKey === entry.key ? 0 : -1} draggable={!locked && !absent && renaming !== entry.key && (!embedded || entry.kind === 'file')}
          onClick={(event) => list.choose(entry.key, event)}
          onContextMenu={(event) => void menu(list.context(entry.key, event))}
          onDragStart={(event) => {
            // In the bottom panel a file goes to a file setting in the Inspector (F-028).
            if (embedded) {
              const extension = entry.name.match(/\.[^.]+$/)?.[0] ?? '';
              event.dataTransfer.setData(fileMime, entry.id);
              event.dataTransfer.setData(fileExtensionMime(extension), '');
              event.dataTransfer.effectAllowed = 'link';
              return;
            }
            const keys = list.selected.includes(entry.key) ? list.selected : [entry.key];
            if (entry.kind === 'photo') event.dataTransfer.setData(photoMime, entry.id);
            if (entry.kind === 'markdown') event.dataTransfer.setData(textMime, entry.id);
            event.preventDefault(); void api.dragSources(keys);
          }}
          onDoubleClick={() => {
            if (embedded) { if (!locked && !(entry.kind === 'file' ? problem : absent)) preview(); return; }
            if (!locked && !problem) void act({ action: 'reveal', keys: list.selected.includes(entry.key) ? list.selected : [entry.key] });
          }}>
          <span className={'asset-icon' + (embedded ? ' asset-icon-document' : '')}>{embedded ? <DocumentIcon src={documentIcon(fileExtension(entry.name))} kind={entry.kind} />
            : entry.kind === 'photo' && summary.photos[entry.id] ? <img src={summary.photos[entry.id]} alt="" /> : <Glyph kind={entry.kind} />}</span>
          <span className="asset-name" title={file?.path ?? entry.name}><span className="asset-description">{renaming === entry.key
            ? <RenameField name={entry.name} done={(name) => {
                setRenaming(undefined);
                if (name !== undefined && name !== entry.name) void act({ action: 'rename', key: entry.key, name });
              }} />
            : <strong>{entry.name}</strong>}
            {(file?.linked || problem) && sourceFolderName(entry) && <span className="muted">{sourceFolderName(entry)}</span>}</span></span>
          {!embedded && view.value.showSource && <SourceBadge origin={sourceOrigin(entry)!} labelled className="asset-storage muted" />}
          <span className="asset-status">{entry.kind === 'markdown' && <EditMarkdown api={api} id={entry.id} name={entry.name} disabled={locked || absent} failure={(message) => setError({ message })} />}{entry.kind === 'photo' && view.value.showTime && <span className="muted" title={photoDate(summary, entry.id)?.capturedEstimated ? 'Estimated from file modification time' : undefined}>{captureLabel(photoDate(summary, entry.id)?.captured, photoDate(summary, entry.id)?.capturedEstimated)}{photoDate(summary, entry.id)?.capturedEstimated ? ' ≈' : ''}</span>}{entry.kind === 'photo' && <SourceMarks marks={shownMarks(view.value, bookPhotoMarks(summary, entry.id))} />}<span className="muted" title={placements(entry).length ? undefined : aside(entry)}>{placements(entry).length ? placements(entry).length + '×' : aside(entry) ? 'Set aside' : 'Not used'}</span>{badge && <span className={'source-badge' + (status?.pending || status?.away ? '' : ' warning')} title={status?.outOfDate ? outOfDateNote(status) : [status?.problem, unreadableHelp(status)].filter(Boolean).join(' ')}>{badge}</span>}
            {view.value.showSource ? embedded && <SourceBadge origin={sourceOrigin(entry)!} className="asset-origin" />
              : file?.linked && <span className="asset-linked" role="img" aria-label="Linked to original file" title="Linked to original file"><Icon name="link" size={16} /></span>}
          </span>
        </div></Fragment>;
      })}

      {!shown.length && (embedded ? <p className="asset-empty muted">{entries.length ? 'No matching assets' : 'No assets'}</p>
        : <div className="window-empty">
          <strong>{entries.length ? 'No matching assets' : 'No assets'}</strong>
          {entries.length ? <button onClick={() => { setSearch(''); setFilter({}); setAttention(false); setKind('all'); }}>Clear Search and Filters</button>
            : <span>Drop files here or choose Import… to add them to this book.</span>}
        </div>)}
    </div>
    {leftovers.length > 0 && <section className="asset-leftovers" aria-label="Files the book no longer uses">
      <button type="button" className="asset-leftovers-title" aria-expanded={leftoversOpen} onClick={() => setLeftoversOpen(!leftoversOpen)}>
        <Icon name="chevron" size={14} />{leftovers.length === 1 ? '1 file' : leftovers.length + ' files'} the book no longer uses · {bytes(leftovers)}</button>
      {leftoversOpen && <>
        <p className="muted">Left in the book by removed assets or undone imports. Nothing you can undo needs them.</p>
        <ul>{leftovers.map((file) => <li key={file.path} data-leftover={file.path}>
          <label><input type="checkbox" checked={!kept.includes(file.path)} disabled={locked} onChange={(event) => setKept(event.target.checked ? kept.filter((path) => path !== file.path) : [...kept, file.path])} />
            <span title={file.path}>{leftoverName(file.path)}</span></label>
          <span className="muted">{formatStorage(file.size)}</span>
          <button type="button" disabled={locked} onClick={() => void act({ action: 'reveal-leftovers', paths: [file.path] })}>Show in Finder</button>
        </li>)}</ul>
        <button type="button" disabled={locked || !leaving.length} onClick={() => void act({ action: 'trash-leftovers', paths: leaving.map(({ path }) => path) })}>
          Move {leaving.length === 1 ? '1 File' : leaving.length + ' Files'} to Trash…</button>
      </>}
    </section>}
    <Footer className="asset-status-bar">
      {progress ? <span className="asset-progress" role="status"><TaskStatus progress={progress} cancel={progress.cancel ? () => void api.cancelExport() : undefined} /></span>
        : <span className="muted">{shown.length} of {entries.length}{chosen.length ? ' · ' + chosen.length + ' selected' : !embedded && !loading ? ' · ' + shown.filter(entry => !placements(entry).length).length + ' unused' : ''}{loading ? ' · ' + loading + (loading === 1 ? ' preview' : ' previews') + ' loading' : ''}</span>}
      {!embedded && chosen.length > 0 && <button disabled={locked} aria-haspopup="menu" onClick={event => void menu(list.selected, event.currentTarget)}>Actions <Icon name="chevron" size={12} /></button>}
      {missing > 0 && <button disabled={locked} onClick={() => void act({ action: 'locate-folder', keys: everyKey(({ key }) => offers(key, 'locate-folder')) })}>Locate Folder…</button>}
      {outOfDate.length > 0 && <button disabled={locked} title={outOfDateNote(outOfDate.every((entry) => sourceProvider(entry) === 'lightroom') ? outOfDate[0] : outOfDate.find((entry) => sourceProvider(entry) !== 'lightroom'))}
        onClick={() => void act({ action: 'refresh', keys: outOfDate.map(({ key }) => key) })}>
        Refresh {outOfDate.length === 1 ? '1 Photo' : outOfDate.length + ' Photos'}{outOfDate.every((entry) => sourceProvider(entry) === 'lightroom') ? ' from Lightroom' : ''}</button>}
      {launchable.length > 0 && <button disabled={locked} onClick={() => void act({ action: 'launch', keys: launchable.map(({ key }) => key) })}>Open Lightroom Classic</button>}
      {allowable.length > 0 && <button disabled={locked} onClick={() => void act({ action: 'allow', keys: allowable.map(({ key }) => key) })}>Allow Access to Photos…</button>}
      {linked > 0 && <button disabled={locked || (chosen.length > 0 && !copyCount)} onClick={() => void act({ action: 'collect', keys: copyKeys })}>
        {chosen.length ? 'Copy ' + copyCount + ' Selected into Book…' : 'Copy All ' + linked + ' into Book…'}</button>}
    </Footer>
    {error && <p role="alert" data-error-code={error.code} className="error-text">{error.message}</p>}{notice && <p role="status">{notice}</p>}
  </section>;
}

// The name a file was imported by, without the folder and the ID ImageFlow puts before it.
const leftoverName = (path: string) => path.slice(path.indexOf('/') + 1).replace(/^(?:ph|tx|fl)-[0-9a-f-]{12}-/, '');

// Edits an asset's name in its row, as in Finder: the name without its extension is selected; Return or leaving the
// field renames, Escape keeps the name. Keys stay in the field, so Space or arrows do not act on the list.
export function RenameField({ name, done }: { name: string; done: (name?: string) => void }) {
  const input = useRef<HTMLInputElement>(null);
  const finished = useRef(false);
  const finish = (value?: string) => { if (finished.current) return; finished.current = true; done(value); };
  useEffect(() => {
    const field = input.current;
    if (!field) return;
    field.focus();
    const dot = name.lastIndexOf('.');
    field.setSelectionRange(0, dot > 0 ? dot : name.length);
  }, []);
  return <input ref={input} className="asset-rename" aria-label={'New name for ' + name} defaultValue={name} spellCheck={false}
    onClick={(event) => event.stopPropagation()} onDoubleClick={(event) => event.stopPropagation()}
    onKeyDown={(event) => {
      event.stopPropagation();
      if (event.key === 'Enter') { event.preventDefault(); finish(event.currentTarget.value.trim() || undefined); }
      else if (event.key === 'Escape') { event.preventDefault(); finish(); }
    }}
    onBlur={(event) => finish(event.currentTarget.value.trim() || undefined)} />;
}
