// Backups of text typed on the page (InlineTextEditor) that has not been saved yet. Typing lives only in the editor's
// frame until it is saved, so whatever closes the editor without saving (Escape, Discard, a re-render that loses the
// field, a crash or quit) would otherwise lose it. Each field keeps the drafts of its last few editor sessions in this
// window's local storage; opening the field again offers the newest one from an earlier session. A successful save
// of the field clears them. Drafts never leave this computer and are not part of the book.

export type InlineDraft = { session: string; text: string; before: string; at: number };
/** Sent to the window whenever the backups were written: the native app keeps a copy of them, as this storage goes with its page's browser. */
export const inlineDraftsWritten = 'imageflow-inline-drafts';
type Store = Pick<Storage, 'getItem' | 'setItem'>;
type Drafts = Record<string, InlineDraft[]>;

const storageKey = 'imageflow.inline-text-drafts';
const perField = 3;
const fields = 40;
const maximumAge = 30 * 24 * 60 * 60 * 1000;

/** The field a draft belongs to: a parameter at an occurrence's spread and page, or a photo box's caption. */
export const inlineDraftField = (book: string, spread: string, page: string | undefined, key: string, captionBox?: string) =>
  JSON.stringify([book, spread, page ?? '', captionBox === undefined ? key : 'caption:' + captionBox]);

const defaultStore = (): Store | undefined => { try { return localStorage; } catch { return undefined; } };

function load(store: Store | undefined, now: number): Drafts {
  try {
    const parsed: unknown = JSON.parse(store?.getItem(storageKey) ?? '{}');
    if (!parsed || typeof parsed !== 'object') return {};
    const drafts: Drafts = {};
    for (const [field, list] of Object.entries(parsed)) {
      if (!Array.isArray(list)) continue;
      const valid = list.filter((draft): draft is InlineDraft => !!draft && typeof draft.session === 'string' && typeof draft.text === 'string' &&
        typeof draft.before === 'string' && typeof draft.at === 'number' && now - draft.at < maximumAge);
      if (valid.length) drafts[field] = valid;
    }
    return drafts;
  } catch { return {}; }
}

function store(target: Store | undefined, drafts: Drafts) {
  // The fields with the newest drafts are kept.
  const kept = Object.entries(drafts).filter(([, list]) => list.length)
    .sort(([, a], [, b]) => b[0].at - a[0].at).slice(0, fields);
  try { target?.setItem(storageKey, JSON.stringify(Object.fromEntries(kept))); } catch { /* A backup is best effort. */ }
  if (typeof window !== 'undefined') window.dispatchEvent(new Event(inlineDraftsWritten));
}

/** Records this session's typing for the field, newest first. Typing back to the saved text removes the backup. */
export function backUpInlineDraft(field: string, draft: InlineDraft, target = defaultStore(), now = Date.now()) {
  const drafts = load(target, now);
  const others = (drafts[field] ?? []).filter(({ session }) => session !== draft.session);
  drafts[field] = draft.text === draft.before ? others : [draft, ...others].slice(0, perField);
  store(target, drafts);
}

/** The newest draft of an earlier session that differs from the field's text now, to offer when the field opens. */
export function recoverableInlineDraft(field: string, session: string, current: string, target = defaultStore(), now = Date.now()) {
  return load(target, now)[field]?.find((draft) => draft.session !== session && draft.text !== current);
}

/** Removes one session's draft of the field, or all of them (after the field is saved). */
export function forgetInlineDraft(field: string, session?: string, target = defaultStore(), now = Date.now()) {
  const drafts = load(target, now);
  if (!drafts[field]) return;
  drafts[field] = session === undefined ? [] : drafts[field].filter((draft) => draft.session !== session);
  store(target, drafts);
}
