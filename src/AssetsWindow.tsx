import { useEffect, useEffectEvent, useRef, useState } from 'react';
import type { DesktopApi, ProjectSummary } from './desktop';
import { usePhotoView } from './PhotoViewMenu';
import { isPhotoViewCommand } from './photo-view';
import { sourceList } from './source-items';
import { bookTitle } from './book-name';
import { QuickLook } from './Sources';
import { shownAssetUsage } from './asset-usage';
import type { SourceRef } from './source-items';
import { SourceManager } from './SourceManager';
import { isTextField } from './text-focus';

export function AssetsWindow({ api }: { api?: DesktopApi }) {
  const [summary, setSummary] = useState<ProjectSummary>();
  const photoView = usePhotoView(summary?.viewKey ?? summary?.folder);
  const onCommand = useEffectEvent((id: string) => { if (isPhotoViewCommand(id)) photoView.command(id); });
  useEffect(() => api?.onCommand(onCommand), [api]);
  // Typing in the search or a rename field: ⌘Z and ⇧⌘Z are then the field's own, as in the book window.
  useEffect(() => {
    if (!api) return;
    let text = false;
    const focus = () => { const next = isTextField(document.activeElement); if (next !== text) { text = next; void api.setAssetsTextEditing(next); } };
    document.addEventListener('focusin', focus); document.addEventListener('focusout', focus);
    focus();
    return () => { document.removeEventListener('focusin', focus); document.removeEventListener('focusout', focus); };
  }, [api]);
  const [quick, setQuick] = useState<SourceRef>();
  // The assets Manage Assets showed under its filter when Quick Look opened: what it steps through.
  const [quickIds, setQuickIds] = useState<readonly string[]>();
  const [error, setError] = useState('');
  useEffect(() => { if (summary) document.title = 'Assets — ' + bookTitle(summary.project.title, summary.folder); }, [summary?.folder, summary?.project.title]);
  const [refreshing, setRefreshing] = useState(false);
  const refreshingRef = useRef(false);
  const retry = async (book: ProjectSummary) => {
    if (!api || refreshingRef.current || !Object.values(book.sources ?? {}).some(({ state }) => state !== 'available' && state !== 'unapproved')) return;
    refreshingRef.current = true;
    setRefreshing(true);
    try {
      const result = await api.sourceAction({ action: 'retry' });
      if ('value' in result) { setSummary(result.value.summary); setError(''); }
      else if (result.code !== 'BOOK_BUSY') setError(result.error);
    } catch { setError('Could not refresh assets.'); }
    finally { refreshingRef.current = false; setRefreshing(false); }
  };
  const focus = useEffectEvent(() => { if (summary) void retry(summary); });
  useEffect(() => {
    if (!api) return;
    let active = true;
    let changed = false;
    const stop = api.onProjectChanged((change) => {
      changed = true;
      if ('value' in change) { setSummary(change.value); setError(''); }
      else if ('error' in change) setError(change.error);
    });
    void api.currentProject().then((result) => {
      if (!active || changed) return;
      if ('error' in result) setError(result.error);
      else { setSummary(result.value); void retry(result.value); }
    }).catch(() => { if (active) setError('Could not load assets.'); });
    const onFocus = () => focus();
    window.addEventListener('focus', onFocus);
    return () => { active = false; stop(); window.removeEventListener('focus', onFocus); };
  }, [api]);
  const quickList = (source: SourceRef) => { const all = summary ? sourceList(summary, source.kind, photoView.value) : []; return quickIds?.includes(source.id) ? all.filter(({ id }) => quickIds.includes(id)) : all; };
  return <main className="studio assets-window">
    {summary && api ? <SourceManager view={photoView} api={api} summary={summary} adopt={setSummary} disabled={refreshing} quickLook={(source, shown) => { setQuick(source); setQuickIds(shown); }} /> : !error && <p className="muted">Loading assets…</p>}
    {summary && quick && <QuickLook view={photoView.value} summary={summary} source={quick} list={quickList(quick)} usage={shownAssetUsage(summary)}
      close={() => setQuick(undefined)} navigate={(step) => {
        const ids = quickList(quick).map(({ id }) => id);
        const next = ids[ids.indexOf(quick.id) + step]; if (next) setQuick({ ...quick, id: next });
      }} />}
    {photoView.dialog}
    {error && <p className="error-text" role="alert">{error}</p>}
  </main>;
}
