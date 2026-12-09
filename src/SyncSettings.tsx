import { useEffect, useState } from 'react';
import type { DesktopApi, SyncBackendState } from './desktop';
import type { AppSettings, SyncBackend } from './settings';

const failed = { error: 'ImageFlow could not complete the request.' };

/**
 * Settings → Sync (#306, #461): the one backend this Mac syncs through (ADR 0012), off until turned on and never
 * preselected, and how it syncs. Releases offer Off and iCloud (one click each). A folder is offered only for
 * development and tests (`IMAGEFLOW_SYNC_FOLDER=1`), chosen in the app's own dialog. Which books sync is the Sync
 * window's.
 *
 * The pane keeps a fixed height in every state, so the window never changes height while it is used: errors or notes
 * have a line kept for them, and what a row says stays on that row.
 */
export function SyncSettings({ api, settings, choose }: { api?: DesktopApi; settings?: AppSettings; choose: (patch: Partial<AppSettings>) => Promise<void> }) {
  const [state, setState] = useState<SyncBackendState>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const configuredKey = JSON.stringify(settings?.sync ?? null);
  useEffect(() => {
    if (!api) return;
    let active = true;
    void api.syncBackendState().then((answer) => { if (active && 'value' in answer) setState(answer.value); });
    return () => { active = false; };
  }, [api, configuredKey]);

  async function act(request: () => Promise<{ error: string } | { value: unknown }>) {
    if (!api) return;
    setBusy(true);
    setError('');
    const answer = await request().catch(() => failed);
    if ('error' in answer) setError(answer.error);
    setBusy(false);
  }
  function pick(kind: 'off' | SyncBackend['kind']) {
    if (!api) return;
    if (kind === 'folder') void act(() => api.chooseSyncFolder());
    else void act(() => api.saveSyncBackend(kind === 'off' ? null : { backend: { kind: 'icloud' } }));
  }

  if (state && !state.available) return null;
  const disabled = !api || !settings || busy;
  const sync = settings?.sync;
  const current = sync?.kind ?? 'off';
  // iCloud is listed only by a build entitled to it (or while it is the setting), never preselected.
  const kinds: { kind: 'off' | SyncBackend['kind']; label: string }[] = [{ kind: 'off', label: 'Off' },
    ...(state?.icloud || current === 'icloud' ? [{ kind: 'icloud' as const, label: 'iCloud' }] : []),
    ...(state?.folder || current === 'folder' ? [{ kind: 'folder' as const, label: 'Folder' }] : [])];
  const on = !!sync && !state?.unusable;
  // A setting this build does not use (iCloud without its entitlements), or an iCloud that cannot be used now, says so.
  const problem = error || state?.unusable || (current === 'icloud' && state?.icloud?.available === false ? state.icloud.message : '') || '';
  const note = !problem && state && !state.icloud && !state.folder ? 'iCloud sync requires a signed release of ImageFlow.' : '';
  const place = sync?.kind === 'folder' ? sync.path.split('/').filter(Boolean).at(-1) ?? sync.path : '';
  return <div className="settings-form sync-settings">
    <span className="settings-label" id="sync-through-label">Sync through:</span>
    <div className="settings-control sync-through">
      <div className="appearance-options" role="radiogroup" aria-labelledby="sync-through-label">
        {kinds.map(({ kind, label }) => <label key={kind}>
          <input type="radio" name="sync-kind" value={kind} disabled={disabled} checked={!!settings && current === kind} onChange={() => pick(kind)} /><span>{label}</span></label>)}
      </div>
      {place && <><span className="sync-place" title={sync?.kind === 'folder' ? sync.path : place}>{place}</span>
        <button disabled={disabled} onClick={() => pick('folder')}>Change…</button></>}
    </div>
    <span className="settings-label">Books:</span>
    <div className="settings-control"><button disabled={disabled || !on} onClick={() => void api!.showSync()}>Manage Synced Books…</button></div>
    <span className="settings-label" id="sync-options-label">Options:</span>
    <div className="settings-control" role="group" aria-labelledby="sync-options-label">
      <label className="pc-switch" title="Books take changes from your other Macs when they open or come to the front, and send their own after you stop editing and when they close. A book changed on two Macs waits for File → Sync → Sync Now.">
        <input type="checkbox" checked={settings?.syncAutomatically !== false} disabled={!settings || !on}
          onChange={(event) => void choose({ syncAutomatically: event.target.checked })} />Sync automatically</label>
      <label className="pc-switch" title="Synced books download their originals in the background. Off: only previews, until File → Sync → Download Originals.">
        <input type="checkbox" checked={settings?.keepOriginals !== false} disabled={!settings || !on}
          onChange={(event) => void choose({ keepOriginals: event.target.checked })} />Keep originals on this Mac</label>
    </div>
    <p className={'sync-problem' + (problem ? ' error-text' : note ? ' muted' : '')} role={problem ? 'alert' : undefined} title={problem || note || undefined}>{problem || note}</p>
  </div>;
}
