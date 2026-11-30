import { mkdir, readFile, rename, writeFile } from 'node:fs/promises';
import { dirname, isAbsolute } from 'node:path';
import { normalizeS3Backend, s3BackendError } from './sync-backend';
import { isUpdateChannel } from '../src/update-feed';
import { defaultSettings } from '../src/settings';
import type { AppSettings, FolderSyncBackend, S3SyncBackend, SyncBackend } from '../src/settings';

/** A sync backend as stored, checked per kind (ADR 0012). */
function syncBackend(value: unknown): SyncBackend {
  const backend = value as (Partial<Omit<FolderSyncBackend, 'kind'>> & { kind?: string }) | null;
  switch (backend && typeof backend === 'object' ? backend.kind : undefined) {
    case 'folder':
      if (Object.keys(backend!).length === 2 && typeof backend!.path === 'string' && isAbsolute(backend!.path) && backend!.path.length <= 4096) return { kind: 'folder', path: backend!.path };
      break;
    case 'icloud':
      if (Object.keys(backend!).length === 1) return { kind: 'icloud' };
      break;
    case 's3':
      if (Object.keys(backend!).every((key) => ['kind', 'endpoint', 'region', 'bucket', 'prefix', 'addressing'].includes(key))) {
        const problem = s3BackendError(backend as unknown as Partial<S3SyncBackend>);
        if (problem) throw new Error('Invalid sync setting: ' + problem);
        return normalizeS3Backend(backend as unknown as S3SyncBackend);
      }
      break;
  }
  throw new Error('Invalid sync setting.');
}

// The settings a patch may name. The three of sync are read from the file together: they belong to one backend.
const plainKeys = ['appearance', 'newBookSize', 'automaticUpdates', 'updateChannel', 'agentAccess', 'keepOriginals', 'syncAutomatically'];
const syncKeys = ['sync', 'syncSetup', 'syncBooksUnchosen'];
// Removed during the betas, and dropped from a file that still has them. The former development-only app default
// (`importMode`) does not override a book's own future-import policy. Faster book updates (beta.12 to beta.15) was
// removed: rendering each edit in new frames measured as fast. So was the folder for downloaded books (up to beta.22):
// Download asks where each book goes (#303).
const removedKeys = ['importMode', 'fasterBookUpdates', 'booksFolder'];
// Written by the store itself, never by a patch: a final release has run on this profile (see `load`).
const graduatedKey = 'updateChannelGraduated';

// Strict: a patch comes from this version's own code or from a window over IPC, so a key it does not know is a mistake.
// Reading the file is lenient instead (`load`), because a newer version may have written it.
function applyPatch(current: AppSettings, patch: unknown): AppSettings {
  if (!patch || typeof patch !== 'object' || Array.isArray(patch) ||
      Object.keys(patch).some((key) => !plainKeys.includes(key) && !syncKeys.includes(key))) throw new Error('Invalid app settings.');
  const appearance = 'appearance' in patch ? patch.appearance : current.appearance;
  if (appearance !== 'light' && appearance !== 'dark' && appearance !== 'system') throw new Error('Invalid appearance setting.');
  const newBookSize = 'newBookSize' in patch ? patch.newBookSize as { width?: unknown; height?: unknown } : current.newBookSize;
  if (newBookSize && (!Number.isInteger(newBookSize.width) || !Number.isInteger(newBookSize.height) ||
      Number(newBookSize.width) < 560 || Number(newBookSize.width) > 4000 || Number(newBookSize.height) < 420 || Number(newBookSize.height) > 3000)) throw new Error('Invalid window size.');
  const automaticUpdates = 'automaticUpdates' in patch ? patch.automaticUpdates : current.automaticUpdates;
  if (typeof automaticUpdates !== 'boolean') throw new Error('Invalid automatic update setting.');
  const updateChannel = 'updateChannel' in patch ? patch.updateChannel : current.updateChannel;
  if (!isUpdateChannel(updateChannel)) throw new Error('Invalid update channel.');
  const agentAccess = 'agentAccess' in patch ? patch.agentAccess : current.agentAccess;
  if (agentAccess !== undefined && typeof agentAccess !== 'boolean') throw new Error('Invalid agent access setting.');
  const keepOriginals = 'keepOriginals' in patch ? patch.keepOriginals : current.keepOriginals;
  if (keepOriginals !== undefined && typeof keepOriginals !== 'boolean') throw new Error('Invalid keep originals setting.');
  const syncAutomatically = 'syncAutomatically' in patch ? patch.syncAutomatically : current.syncAutomatically;
  if (syncAutomatically !== undefined && typeof syncAutomatically !== 'boolean') throw new Error('Invalid automatic sync setting.');
  const sync = 'sync' in patch ? patch.sync : current.sync;
  const unchosen = 'syncBooksUnchosen' in patch ? patch.syncBooksUnchosen : current.syncBooksUnchosen;
  if (unchosen !== undefined && unchosen !== null && unchosen !== true) throw new Error('Invalid sync setting.');
  const setup = 'syncSetup' in patch ? patch.syncSetup : current.syncSetup;
  if (setup !== undefined && setup !== null && (typeof setup !== 'string' || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(setup))) throw new Error('Invalid sync setting.');
  const backend = sync !== undefined && sync !== null ? syncBackend(sync) : undefined;
  return { appearance, automaticUpdates, updateChannel, ...(newBookSize ? { newBookSize: newBookSize as {width:number;height:number} } : {}),
    ...(agentAccess ? { agentAccess: true } : {}), ...(keepOriginals === false ? { keepOriginals: false } : {}),
    ...(syncAutomatically === false ? { syncAutomatically: false } : {}), ...(backend ? { sync: backend } : {}),
    // Both belong to a backend: turning sync off ends the set-up and answers the former question.
    ...(backend && setup ? { syncSetup: setup } : {}), ...(backend && unchosen === true ? { syncBooksUnchosen: true as const } : {}) };
}

export class SettingsStore {
  value: AppSettings;
  private writes = Promise.resolve();
  // What the file holds that this version does not use: keys it does not know, and values of known keys it cannot read
  // (a later appearance, a sync backend of a kind a newer version added). Both are written back as they were, so a
  // newer version finds them again after this one saved its own settings, as a book keeps the fields an older
  // version does not know (ADR 0010). A kept value stands in the file in place of this version's default for its key,
  // until a value is set here.
  private kept: Record<string, unknown> = {};
  // The update channel is stored only once it was chosen in Settings. Until then `value.updateChannel` is the channel
  // of the running version, which `initial` carries (Beta for a -beta.N build, Stable otherwise), so an installation
  // that never chose follows whatever it is updated to.
  private channelChosen = false;
  private graduated = false;
  /** `finalRelease`: the running version is a final release (1.0.0), not a beta, rehearsal or development version. */
  constructor(private file: string, initial: AppSettings = defaultSettings, private finalRelease = false) { this.value = { ...initial }; }

  async load() {
    let saved: Record<string, unknown>;
    // Also without a file: a new installation of a final release has nothing to drop, now or later.
    this.graduated = this.finalRelease;
    try {
      const parsed: unknown = JSON.parse(await readFile(this.file, 'utf8'));
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new Error('Invalid app settings.');
      saved = parsed as Record<string, unknown>;
    }
    catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ENOENT') console.warn('ImageFlow could not read its settings; using defaults.', error);
      return;
    }
    const kept: Record<string, unknown> = {};
    for (const [key, value] of Object.entries(saved)) if (!plainKeys.includes(key) && !syncKeys.includes(key) && !removedKeys.includes(key) && key !== graduatedKey) kept[key] = value;
    // Betas up to beta.30 stored the channel with every write, a window resize included, so nearly every beta
    // installation has "beta" in its file without anyone having chosen it, and a choice cannot be told from that. The
    // first final release that runs on a profile therefore drops a stored Beta, once: testers graduate to Stable with
    // 1.0.0. The mark of that is saved with the next write, and from then on a stored Beta is a choice and stays. A
    // channel chosen under this version or a later one, beta or final, carries the mark from the start (`update`).
    const graduating = this.finalRelease && saved[graduatedKey] !== true;
    this.graduated ||= saved[graduatedKey] === true;
    // One setting at a time: a value this version cannot read keeps its default here and costs the others nothing.
    for (const key of plainKeys) {
      if (!(key in saved) || (key === 'updateChannel' && graduating && saved[key] === 'beta')) continue;
      try { this.value = applyPatch(this.value, { [key]: saved[key] }); if (key === 'updateChannel') this.channelChosen = true; }
      catch (error) { kept[key] = saved[key]; console.warn('ImageFlow could not read its ' + key + ' setting; using the default.', error); }
    }
    // A sync backend this version cannot read (a kind a newer version added) leaves sync off here.
    const { sync, syncSetup, syncBooksUnchosen } = saved;
    try { this.value = applyPatch(this.value, { sync, ...(syncSetup !== undefined ? { syncSetup } : {}), ...(syncBooksUnchosen === true ? { syncBooksUnchosen } : {}) }); }
    catch (error) {
      for (const key of syncKeys) if (key in saved) kept[key] = saved[key];
      console.warn('ImageFlow could not read its sync setting; sync is off.', error);
      this.kept = kept;
      return;
    }
    // The question has one answer this version knows; any other is kept like the rest that it cannot read.
    if (syncBooksUnchosen !== undefined && syncBooksUnchosen !== null && syncBooksUnchosen !== true) kept.syncBooksUnchosen = syncBooksUnchosen;
    this.kept = kept;
  }

  update(patch: unknown): Promise<AppSettings> {
    const write = this.writes.then(async () => {
      const next = applyPatch(this.value, patch);
      const kept = { ...this.kept };
      // Choosing a backend, or turning sync off, decides all of sync: the set-up kept with an unread backend goes too.
      // That set-up is not replaced by itself: without a backend this version reads, a set-up has nothing to belong to.
      for (const key of Object.keys(patch as object)) for (const named of key === 'sync' ? syncKeys : syncKeys.includes(key) ? [] : [key]) delete kept[named];
      const channelChosen = this.channelChosen || 'updateChannel' in (patch as object);
      // A channel named here was chosen, so it is stored with the mark that keeps a final release from dropping it.
      const graduated = this.graduated || 'updateChannel' in (patch as object);
      const { updateChannel, ...rest } = next;
      await mkdir(dirname(this.file), { recursive: true });
      await writeFile(this.file + '.tmp', JSON.stringify({ ...rest, ...(channelChosen ? { updateChannel } : {}), ...(graduated ? { [graduatedKey]: true } : {}), ...kept }, null, 2) + '\n');
      await rename(this.file + '.tmp', this.file);
      this.value = next;
      this.kept = kept;
      this.channelChosen = channelChosen;
      this.graduated = graduated;
      return next;
    });
    this.writes = write.then(() => {}, () => {});
    return write;
  }

  settled() { return this.writes; }
}
