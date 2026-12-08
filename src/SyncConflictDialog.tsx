import { useEffect, useRef, useState } from 'react';
import type { DesktopApi, SyncConflictPrompt, SyncConflictResolution } from './desktop';
import type { MergeConflictKind, MergeSide } from './sync-merge';

const kindBadge: Partial<Record<MergeConflictKind, string>> = {
  'template-file': 'Template',
  'text-content': 'Markdown',
  'file-content': 'File',
  'spread-order': 'Order',
  'spread-delete-edit': 'Deleted',
  photo: 'Photo',
  cover: 'Cover',
};

function formatRemoteTime(iso: string) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return '';
  return date.toLocaleString(undefined, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
}

type Pending = { key: number; prompt: SyncConflictPrompt; reply: (resolution: SyncConflictResolution | null) => void };

/**
 * Listens for sync conflict resolution prompts from the main process and renders a modal sheet where the user can
 * choose This Mac or Other Mac per conflict (or apply one side everywhere) and optionally keep a backup copy.
 */
export function SyncConflictHost({ api }: { api?: DesktopApi }) {
  const [pending, setPending] = useState<Pending | null>(null);
  const seq = useRef(0);
  useEffect(() => {
    if (!api) return;
    return api.onSyncConflicts((prompt, reply) => {
      const key = ++seq.current;
      setPending((previous) => {
        previous?.reply(null);
        return { key, prompt, reply };
      });
    });
  }, [api]);
  if (!pending) return null;
  return <SyncConflictDialog key={pending.key} prompt={pending.prompt}
    done={(resolution) => { const { reply } = pending; setPending(null); reply(resolution); }} />;
}

export function SyncConflictDialog({ prompt, done }: { prompt: SyncConflictPrompt; done: (resolution: SyncConflictResolution | null) => void }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [choices, setChoices] = useState<Record<string, MergeSide>>(() =>
    Object.fromEntries(prompt.conflicts.map((conflict) => [conflict.id, conflict.winner])));
  const [keepBackup, setKeepBackup] = useState(prompt.suggestBackup);

  useEffect(() => { dialog.current?.showModal(); }, []);

  const allLocal = prompt.conflicts.every((c) => choices[c.id] === 'local');
  const allRemote = prompt.conflicts.every((c) => choices[c.id] === 'remote');
  const setAll = (side: MergeSide) => setChoices(Object.fromEntries(prompt.conflicts.map((c) => [c.id, side])));
  const count = prompt.conflicts.length;
  const remoteTime = formatRemoteTime(prompt.remoteDate);
  const localLabel = prompt.localLabel ?? 'This Mac';
  const remoteLabel = prompt.remoteLabel ?? 'Other Mac';

  return <dialog ref={dialog} className="sync-conflict-dialog" aria-labelledby="sync-conflict-title"
    onCancel={(event) => { event.preventDefault(); done(null); }}>
    <form className="sync-conflict-form" onSubmit={(event) => { event.preventDefault(); done({ byId: choices, defaultSide: allLocal ? 'local' : 'remote', keepBackup }); }}>
      <header className="sync-conflict-header">
        <div className="sync-conflict-heading">
          <h2 id="sync-conflict-title">Resolve {count === 1 ? 'sync conflict' : count + ' sync conflicts'}</h2>
          {remoteTime && <span className="sync-conflict-meta">Other Mac synced {remoteTime}</span>}
        </div>
        <p className="sync-conflict-subtitle">
          Non-conflicting edits from both Macs merge automatically. Choose which version to keep for {count === 1 ? 'this conflict' : 'each conflict'}.
        </p>
      </header>

      <div className="sync-conflict-bulk" role="group" aria-label="Apply one version everywhere">
        <button type="button" className={allLocal ? 'active' : undefined} onClick={() => setAll('local')}>Keep {localLabel} Everywhere</button>
        <button type="button" className={allRemote ? 'active' : undefined} onClick={() => setAll('remote')}>Use {remoteLabel} Everywhere</button>
      </div>

      <ul className="sync-conflict-list">
        {prompt.conflicts.map((conflict) => {
          const selected = choices[conflict.id] ?? conflict.winner;
          const badge = kindBadge[conflict.kind];
          return <li key={conflict.id} className="sync-conflict-row">
            <div className="sync-conflict-row-head">
              <span className="sync-conflict-location">{conflict.location}</span>
              {badge && <span className="sync-conflict-badge">{badge}</span>}
            </div>
            <div className="sync-conflict-options" role="radiogroup" aria-label={conflict.location}
              onKeyDown={(event) => {
                if (!['ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End'].includes(event.key)) return;
                event.preventDefault();
                const next: MergeSide = event.key === 'Home' ? 'local' : event.key === 'End' ? 'remote' : selected === 'local' ? 'remote' : 'local';
                setChoices((current) => ({ ...current, [conflict.id]: next }));
                event.currentTarget.querySelectorAll<HTMLButtonElement>('[role="radio"]')[next === 'local' ? 0 : 1]?.focus();
              }}>
              <button type="button" role="radio" aria-checked={selected === 'local'} tabIndex={selected === 'local' ? 0 : -1}
                className={'sync-conflict-choice' + (selected === 'local' ? ' selected' : '')}
                onClick={() => setChoices((current) => ({ ...current, [conflict.id]: 'local' }))}>
                <span className="sync-conflict-side">{localLabel}</span>
                <span className="sync-conflict-value" title={conflict.localSummary}>{conflict.localSummary}</span>
              </button>
              <button type="button" role="radio" aria-checked={selected === 'remote'} tabIndex={selected === 'remote' ? 0 : -1}
                className={'sync-conflict-choice' + (selected === 'remote' ? ' selected' : '')}
                onClick={() => setChoices((current) => ({ ...current, [conflict.id]: 'remote' }))}>
                <span className="sync-conflict-side">{remoteLabel}</span>
                <span className="sync-conflict-value" title={conflict.remoteSummary}>{conflict.remoteSummary}</span>
              </button>
            </div>
          </li>;
        })}
      </ul>

      <footer className="sync-conflict-footer">
        <label className="sync-conflict-backup">
          <input type="checkbox" checked={keepBackup} onChange={(event) => setKeepBackup(event.target.checked)} />
          <span>Also save a backup copy of this Mac’s version</span>
        </label>
        <div className="sync-conflict-actions">
          <button type="button" onClick={() => done(null)}>Cancel</button>
          <button type="submit" className="primary">Merge &amp; Sync</button>
        </div>
      </footer>
    </form>
  </dialog>;
}
