import { join } from 'node:path';
import { FileHeaderCache } from './sync-header-cache';
import type { CommitHeaderCache } from './sync-header-cache';
import { timedStore } from './sync-log';
import { StoreRemote } from './sync-remote';
import { StoreAccessError } from './sync-store';
import { CloudKitAccessError, CloudKitStore } from './sync-store-cloudkit';
import type { CloudKitNative } from './sync-store-cloudkit';
import { FileKeyIndexCache } from './sync-key-index';
import type { KeyIndexCache } from './sync-key-index';
import { FolderStore } from './sync-store-folder';
import type { SyncBackend } from '../src/settings';

/**
 * Builds the sync remote of this Mac's backend setting (ADR 0012, section 2). The app-level sync service
 * (desktop/sync-service.ts) calls `cloudKitOpener` and hands the remote to every open book; nothing here knows about
 * books.
 */

export type SyncRemoteDependencies = {
  /** Where commit headers and key indexes that were read are kept (`<userData>/Sync Cache` in the app). */
  cacheFolder?: string;
  headerCache?: CommitHeaderCache;
  keyIndex?: KeyIndexCache;
  /** The CloudKit addon of this build (`loadCloudKitNative`), or a fake in tests; without it iCloud is unavailable. */
  cloudKit?: () => CloudKitNative | undefined;
};

/**
 * Opens the iCloud remote at each use (#292): checks that this build may use CloudKit and that the account is available,
 * then reads the iCloud user. The remote belongs to that user: when another Apple ID signs in, the remote is made again,
 * and the key indexes of the former one are forgotten, so nothing this Mac learned about one account's database is
 * used with another's. Its identity (`remote.json`) is then the other account's, and every book that synced reads as
 * synced somewhere else and is asked about. Throws a `CloudKitAccessError` when iCloud cannot be used now.
 */
export function cloudKitOpener({ cloudKit, cacheFolder, headerCache, keyIndex, namespace, accountChanged }: { cloudKit?: () => CloudKitNative | undefined; cacheFolder?: () => string;
  headerCache?: CommitHeaderCache; keyIndex?: KeyIndexCache; namespace?: string;
  /** Told when CloudKit says the account changed (also when it did not), after the user is forgotten: the app reads the status again. */
  accountChanged?: () => void }) {
  const headers = headerCache ?? (cacheFolder ? new FileHeaderCache(join(cacheFolder(), 'Sync Cache')) : undefined);
  const indexes = keyIndex ?? (cacheFolder ? new FileKeyIndexCache(join(cacheFolder(), 'Sync Cache')) : undefined);
  let store: { native: CloudKitNative; store: CloudKitStore; user?: Promise<string> } | undefined;
  let built: { user: string; remote: StoreRemote<CloudKitStore> } | undefined;
  return async () => {
    const native = cloudKit?.();
    if (!native) throw new CloudKitAccessError('notEntitled');
    if (store?.native !== native) {
      const opened: NonNullable<typeof store> = { native, store: new CloudKitStore(native, { namespace }) };
      store = opened;
      // The user is read again only after CloudKit says the account changed (also when it did not, which costs one
      // read). Commits check the user each time (`beforeCommit` below), so a late event never lets one through.
      await opened.store.onAccountChange(() => { opened.user = undefined; accountChanged?.(); }).catch(() => {});
    }
    const current = store;
    const status = await current.store.status();
    if (!status.entitled) throw new CloudKitAccessError('notEntitled');
    if (status.accountStatus !== 'available') throw new CloudKitAccessError(status.accountStatus);
    const reading = current.user ??= current.store.userRecordId();
    reading.catch(() => { if (current.user === reading) current.user = undefined; });
    const user = await reading;
    if (built?.user !== user) {
      // The identity the former remote read last is the one its indexes are kept under.
      const former = built && await built.remote.knownIdentity();
      if (former) await indexes?.forget(former).catch((error) => console.warn('ImageFlow could not forget the keys of the former iCloud account', error));
      // A sync still running when another Apple ID signs in must not finish in that account's database: before each
      // commit, the user is read again, and a commit for another user is refused.
      const beforeCommit = async () => {
        // Through the sync log, like the store's other operations: it is a request of the sync that commits.
        if (await timedStore(current.store).userRecordId() !== user) {
          current.user = undefined;
          throw new StoreAccessError('unavailable', 'The iCloud account changed during the sync. Sync again.');
        }
      };
      built = { user, remote: new StoreRemote(current.store, { headerCache: headers, keyIndex: indexes, beforeCommit }) };
    }
    return built.remote;
  };
}

/** The sync remote of a backend setting, once. */
export async function syncRemoteFor(backend: SyncBackend, dependencies: SyncRemoteDependencies = {}): Promise<StoreRemote> {
  if (backend.kind === 'folder') return new StoreRemote(new FolderStore(backend.path));
  return cloudKitOpener({ ...dependencies, cacheFolder: dependencies.cacheFolder ? () => dependencies.cacheFolder! : undefined })();
}
