import type { IpcMain, IpcMainInvokeEvent } from 'electron';
import { randomUUID } from 'node:crypto';
import { cloudKitAvailability } from './sync-store-cloudkit';
import type { CloudKitStatus } from './sync-store-cloudkit';
import type { SettingsStore } from './settings';
import { channels } from '../src/desktop';
import type { Result, SyncBackendState, SyncCleanUpPlan } from '../src/desktop';
import type { AppSettings, SyncBackend } from '../src/settings';

/**
 * Sync through iCloud ships (#292, #461). iCloud needs a build entitled to it (a release signed with the provisioning
 * profile, `docs/signing.md`): the app says once at startup whether this build is (`setICloudEntitled`, from the
 * CloudKit addon's status), and until it does, or in a build that is not, iCloud is neither offered nor used.
 */
let icloudEntitled = false;
export const setICloudEntitled = (entitled: boolean) => { icloudEntitled = entitled; };
/**
 * The folder backend is for tests and development (ADR 0012): Settings → Sync offers it, and its request answers, only
 * when ImageFlow starts with `IMAGEFLOW_SYNC_FOLDER=1`. A settings file that names a folder is used as it is.
 */
export const folderSyncFlag = () => process.env.IMAGEFLOW_SYNC_FOLDER === '1';
/**
 * The backend this Mac syncs through, as this build may use it: one that names iCloud in a build without the
 * entitlements (a development or ad-hoc build) leaves sync off, neither failing nor syncing; the setting stays for a
 * build that has them.
 */
export function usableBackend(backend: SyncBackend | undefined, icloud = icloudEntitled) {
  return backend?.kind === 'icloud' && !icloud ? undefined : backend;
}

/**
 * Why a settings patch from a window may not carry `sync`, `syncSetup` or `syncBooksUnchosen`, or undefined. A backend
 * is set only through Settings → Sync (`saveSyncBackend`); the generic patch may only turn sync off (`null` or
 * `undefined`). Settings read from disk are not patches from a window and keep their values.
 */
export function syncPatchError(patch: unknown) {
  // Which books may start by themselves with a backend is the main process's to say, never a window's.
  if (patch && typeof patch === 'object' && ('syncBooksUnchosen' in patch || 'syncSetup' in patch)) return 'Sync is set up in Settings → Sync.';
  if (!patch || typeof patch !== 'object' || !('sync' in patch)) return undefined;
  const value = (patch as { sync?: unknown }).sync;
  return value === null || value === undefined ? undefined : 'Choose the sync backend in Settings → Sync.';
}

const message = (error: unknown) => (error instanceof Error ? error.message : 'ImageFlow could not complete the request.');

/**
 * The part of a settings patch that begins a set-up (`AppSettings.syncSetup`), for a backend that replaces `previous`:
 * another backend, or the first one, begins a new one, under which no book there before starts by itself; one that stays
 * the same keeps what it had.
 */
export function syncSetupPatch(previous: SyncBackend | undefined, next: SyncBackend): { syncSetup?: string; syncBooksUnchosen?: null } {
  return JSON.stringify(previous) === JSON.stringify(next) ? {} : { syncSetup: randomUUID(), syncBooksUnchosen: null };
}

export function registerSyncSettings({ ipcMain, owner, windowOwner = owner, settings, cloudKit, cleanUp, changed, setUp }: {
  ipcMain: IpcMain;
  /** What the CloudKit addon says about this build and account; undefined where there is no addon (#292). */
  cloudKit?: () => Promise<CloudKitStatus | undefined>;
  /** Clean Up (#285): `plan` finds what it would delete and deletes nothing; `run` deletes what the last plan found. */
  cleanUp?: { plan: () => Promise<SyncCleanUpPlan>;
    /** Asks in the main process, on the window that asked, then deletes; `cancelled` when the user said no. */
    run: (event: IpcMainInvokeEvent) => Promise<{ bytes: number; objects: number } | { cancelled: true }> };
  owner: (event: IpcMainInvokeEvent) => unknown;
  /** The Sync window, which Clean Up belongs to. */
  windowOwner?: (event: IpcMainInvokeEvent) => unknown;
  settings: SettingsStore;
  /** Called with the new settings after the backend changed, to tell every window. */
  changed: (value: AppSettings) => void;
  /** Called once another backend (or the first one) was set up: the app opens the Sync window, where books are turned on. */
  setUp?: () => void;
}) {
  const state = async (): Promise<SyncBackendState> => {
    const backend = settings.value.sync;
    // A setting that names iCloud in a build without the entitlements leaves sync off, and the pane says so.
    const unusable = !!backend && !usableBackend(backend);
    return { available: true,
      ...(unusable ? { unusable: 'iCloud sync is not available in this build of ImageFlow, so sync is off on this Mac.' } : {}),
      ...(folderSyncFlag() ? { folder: true as const } : {}), ...await icloud() };
  };
  // iCloud is offered only by a build entitled to it; whether the account can use it now is asked each time.
  const icloud = async (): Promise<Pick<SyncBackendState, 'icloud'>> => {
    const status = await cloudKit?.().catch(() => undefined);
    if (!status?.entitled) return {};
    const availability = cloudKitAvailability(status);
    return { icloud: availability.available ? { available: true } : { available: false, message: availability.message } };
  };
  const guard = async <T>(event: IpcMainInvokeEvent, run: () => Promise<T>, allowed: typeof owner = owner, name = 'Settings'): Promise<Result<T>> => {
    if (!allowed(event)) return { error: 'Request is only available to ' + name + '.' };
    try { return { value: await run() }; } catch (error) { return { error: message(error) }; }
  };
  /** Tells every window about the backend that was saved, and begins its set-up where it is another one. */
  const saved = (previous: SyncBackend | undefined, value: AppSettings) => {
    changed(value);
    if (value.syncSetup && JSON.stringify(previous) !== JSON.stringify(value.sync)) setUp?.();
  };

  ipcMain.handle(channels.syncBackend, (event): Promise<Result<SyncBackendState>> => guard(event, state));

  ipcMain.handle(channels.saveSyncBackend, (event, request: unknown) => guard(event, async () => {
    const previous = settings.value.sync;
    if (request === null) {
      const value = await settings.update({ sync: null });
      changed(value);
      return state();
    }
    if ((request as { backend?: { kind?: unknown } } | undefined)?.backend?.kind === 'icloud') {
      if (Object.keys((request as { backend: object }).backend).length !== 1) throw new Error('Invalid sync setting.');
      const offered = (await icloud()).icloud;
      if (!offered) throw new Error('iCloud sync is not available in this build of ImageFlow.');
      if (!offered.available) throw new Error(offered.message);
      const value = await settings.update({ sync: { kind: 'icloud' }, ...syncSetupPatch(previous, { kind: 'icloud' }) });
      saved(previous, value);
      return state();
    }
    throw new Error('Invalid sync setting.');
  }));

  ipcMain.handle(channels.syncCleanUpPlan, (event) => guard(event, async () => {
    if (!cleanUp || !usableBackend(settings.value.sync)) throw new Error('Sync is off on this Mac.');
    return cleanUp.plan();
  }, windowOwner, 'the Sync window'));
  ipcMain.handle(channels.syncCleanUp, (event) => guard(event, async () => {
    if (!cleanUp || !usableBackend(settings.value.sync)) throw new Error('Sync is off on this Mac.');
    return cleanUp.run(event);
  }, windowOwner, 'the Sync window'));
}
