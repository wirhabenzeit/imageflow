// Editing a book that the native app edits itself (docs/decisions/0018): the page asks the app for an edit, as operations of
// mac/Sources/Agents/CommandSchemas.swift, and the app tells it what each edit changed, whoever made it. The page then shows its book with
// that change instead of loading the book again. docs/development/native/documents-and-window.md, "Edits from the page", describes the whole.
//
// Two ways lead here: the app's changes, one after the other, and its whole books (`projectChanged`),
// which follow the same edits a moment later or bring what a change cannot (a new picture, another template). `order` counts
// the states of the book in both, so whatever is not newer than the page is left out.
import type { CaptionRequest, EditOperation, HistoryState, ProjectChange, ProjectSummary } from '../../../src/desktop';
import type { PageChannel } from '../../../src/page-channel';
import type { AppAsks } from '../../../src/page-protocol';
import type { PageSide, Project, RenderProject, SpreadState } from '../../../src/project';

/** What an edit is meant for: the layout of a sheet (a spread's ID or `cover`) or of one of its pages, a box there with what
 * is in it, and values the edit replaces. `requestEdit` of src/page-protocol.ts. */
export type EditBasis = {
  sheet: string; page?: PageSide; layout: string;
  box?: { id: string; kind: 'photo' | 'text'; source?: string };
  /** A parameter by its edit path, or a text of a photo (`title`, `caption`, `credit`, `altText`); no `value` where there is none. */
  values?: ({ parameter: string; value?: unknown } | { photo: string; field: string; value?: unknown })[];
};

/** How an edit is asked for again whose answer did not come. `answerOnly`: another edit was sent since, over which it is not to be carried out now
 * (`requestEdit` of src/page-protocol.ts). */
export type AskedAgain = { timeoutMs: number; answerOnly: boolean };

/** What the editor needs of a host that edits the book itself. */
export type HostEdits = {
  /** The page shows what the edit changed when this resolves; `applied` is false for one that left the book as it was. A
   * refused edit rejects with the app's words and `code`. Without `expects` the edit is refused if its sheet has changed since
   * the page's book; with it, if what it names is no longer so.
   *
   * Without an answer it rejects with an error of the channel (`isOutcomeUnknown`). The same object can then be asked `again`: it goes to the app as it
   * went the first time, whatever the page shows by now, and the app does it once. */
  request(edit: { operations: EditOperation[]; label?: string; expects?: EditBasis; operationId?: string }, again?: AskedAgain): Promise<{ applied: boolean; label?: string }>;
  /** As `request`, for a caption. */
  caption(request: CaptionRequest & { label?: string; operationId?: string }, again?: AskedAgain): Promise<{ applied: boolean; label?: string }>;
  /** The listener shows the book, or says that it cannot now: the whole book then comes from the app. */
  onChange(listener: (next: ProjectSummary) => boolean): () => void;
  /** The editor shows this book from now on. */
  adopted(summary: ProjectSummary): void;
  /** Whether the page shows this state of the app's book, or a later one. */
  isBehind(summary: Pick<ProjectSummary, 'id' | 'followed'>): boolean;
  /** The user is dragging this photo or text out of its box, or not any more: the app takes the drag over where it leaves the page. */
  carrying(item?: { kind: 'photo' | 'text'; source: string; spread: string; page?: PageSide; box: string }): void;
};

/** `LiveChange.record` of mac/Sources/BookCore, as far as a page can take it in place. */
type Change = {
  spreads?: { index: number; id: string; state: SpreadState }[];
  moved?: { id: string; from: number; to: number };
  replaced?: { start: number; count: number; ids: string[] };
  parameters?: { sheet?: string; key: string; value?: unknown }[];
  /** The cover's new data, or true for a book that has none any more. */
  cover?: Project['cover'] | true;
  /** null: the book no longer has it. */
  fields?: Record<string, unknown>;
  sources?: object;
};

/** An edit's basis as `requestEdit` carries it: values as JSON. */
type SentValue = { parameter?: string; photo?: string; field?: string; value?: string };

/** The project after a change; undefined for a change that needs the whole book. Spreads that did not change keep their
 * identity. */
export function patchProject(project: Project, change: Change): Project | undefined {
  if (change.sources || Object.keys(change.fields ?? {}).some((key) => key !== 'title' && key !== 'importMode')) return undefined;
  const changed = new Map(change.spreads?.map(({ id, state }) => [id, state]));
  let spreads = [...project.spreads];
  if (change.moved) {
    const { id, from, to } = change.moved;
    const [moved] = spreads.splice(from, 1);
    if (moved?.id !== id) return undefined;
    spreads.splice(to, 0, moved);
  }
  if (change.replaced) {
    const { start, count, ids } = change.replaced;
    const known = new Map(spreads.map((spread) => [spread.id, spread]));
    const next = ids.map((id) => changed.get(id) ?? known.get(id));
    if (next.includes(undefined)) return undefined;
    spreads.splice(start, count, ...next as SpreadState[]);
  }
  for (const { index, id, state } of change.spreads ?? []) {
    if (spreads[index]?.id !== id) return undefined;
    spreads[index] = state;
  }
  const next: Project = { ...project, spreads };
  if (change.cover === true) delete next.cover;
  else if (change.cover) next.cover = change.cover;
  for (const [key, value] of Object.entries(change.fields ?? {})) {
    if (value === null) delete (next as Record<string, unknown>)[key];
    else (next as Record<string, unknown>)[key] = value;
  }
  // The values of a sheet's parameters are in its data; those of the whole document are only here.
  for (const { sheet, key, value } of change.parameters ?? []) {
    if (sheet !== undefined) continue;
    if (next.params === project.params) next.params = { ...project.params };
    if (value === undefined) delete next.params[key];
    else next.params[key] = value as Project['params'][string];
  }
  return next;
}

/** `readData`: what the app draws a whole book with, which holds for every change of it. */
export function createHostEdits(channel: Pick<PageChannel, 'request' | 'answer' | 'event'>, readData: (id: string) => Promise<RenderProject | null>) {
  /** What the page shows: `revision` is the app's name of the book, `shown.id` the one of its drawing. */
  let shown: ProjectSummary | undefined, revision: string | undefined, order = -1;
  /** The last book that came whole. */
  let whole: ProjectSummary | undefined, drawn: Promise<RenderProject | null> | undefined;
  /** The projects of the changes since, for the frames that draw them. */
  const patched = new Map<string, Project>();
  let listener: ((next: ProjectSummary) => boolean) | undefined;

  // By ID: a book lists its photos in the order they were read, which is another one each time.
  const byId = (entries: object = {}) => Object.entries(entries).sort(([a], [b]) => (a < b ? -1 : 1));
  const drawnPictures = ({ photos, photoRevisions, photoSizes, texts }: ProjectSummary) => JSON.stringify([photos, photoRevisions, photoSizes, texts].map(byId));
  const pictures = (summary: ProjectSummary) => drawnPictures(summary) + JSON.stringify(byId(summary.sources));
  const isBehind: HostEdits['isBehind'] = ({ id, followed }) => id === shown?.id || (followed?.order ?? -1) < order;

  channel.answer('applyChange', ({ from, to, order: next, change, undo, redo }) => {
    if (next <= order) return { taken: true };
    if (!shown || from !== revision) return { taken: false };
    const history: HistoryState = { ...(undo ? { undo } : {}), ...(redo ? { redo } : {}) };
    if (from === to) {
      order = next;
      return { taken: true };
    }
    const project = patchProject(shown.project, JSON.parse(change) as Change);
    if (!project) return { taken: false };
    patched.set(to, project);
    // The frames ask for the last few only.
    while (patched.size > 16) patched.delete(patched.keys().next().value!);
    if (!listener?.({ ...shown, id: to, followed: { revision: to, order: next }, project, history })) {
      patched.delete(to);
      return { taken: false };
    }
    return { taken: true };
  });

  const answered = (answer: { outcome: string; label?: string; code?: string; message?: string }) => {
    if (answer.outcome === 'refused') throw Object.assign(new Error(answer.message ?? 'The change was not made.'), { code: answer.code });
    return { applied: answer.outcome === 'applied', ...(answer.label ? { label: answer.label } : {}) };
  };

  /** The edits as they were sent, by what the page asked for. */
  const sent = new WeakMap<object, AppAsks['requestEdit' | 'saveCaption']['params']>();
  async function ask<K extends 'requestEdit' | 'saveCaption'>(kind: K, edit: object, again: AskedAgain | undefined, make: (revision: string) => AppAsks[K]['params']) {
    let params = sent.get(edit) as AppAsks[K]['params'] | undefined;
    if (!params) {
      if (revision === undefined) throw new Error('The editor has no open book.');
      sent.set(edit, params = make(revision));
    }
    // The app may wait for the template to be read, up to 20 s, before it answers.
    return answered(await channel.request(kind, again?.answerOnly ? { ...params, answerOnly: true } : params, { timeoutMs: again?.timeoutMs ?? 30_000 }));
  }

  const edits: HostEdits = {
    request: (edit, again) => ask('requestEdit', edit, again, (basedOn) => {
      const { operations, label, expects, operationId = crypto.randomUUID() } = edit;
      const { values, ...place } = expects ?? {};
      const basis = expects && { ...place as Omit<EditBasis, 'values'>,
        ...(values ? { values: values.map(({ value, ...of }): SentValue => ({ ...of, ...(value === undefined ? {} : { value: JSON.stringify(value) }) })) } : {}) };
      return { operationId, basedOn, operations: JSON.stringify(operations), ...(label ? { label } : {}), ...(basis ? { expects: basis } : {}) };
    }),
    caption: (edit, again) => ask('saveCaption', edit, again, () => ({ operationId: crypto.randomUUID(), ...edit })),
    onChange(next) { listener = next; return () => { if (listener === next) listener = undefined; }; },
    adopted(summary) {
      shown = summary;
      ({ revision, order } = summary.followed ?? { revision: summary.id, order: -1 });
      if (patched.has(summary.id)) return;
      whole = summary;
      drawn = undefined;
      patched.clear();
    },
    isBehind,
    carrying: (item) => channel.event('carrying', { active: !!item, ...item }),
  };

  return {
    edits,
    /** What the frames draw. Never null for a change: a frame that is there is then updated where it is. */
    async renderData(id: string) {
      const project = patched.get(id);
      if (!project && id !== whole?.id) return readData(id);
      const data = await (drawn ??= readData(whole!.id));
      if (!data) drawn = undefined;
      return data && (project ? { ...data, project } : data);
    },
    /** What the editor is to hear of a change the app tells: nothing of a book the page has, or is past. */
    changes(change: ProjectChange): ProjectChange[] {
      // Said again with the book that comes: the one that is being read may turn out to be old.
      if ('building' in change) return [];
      if (!('value' in change)) return [change];
      const next = change.value;
      if (next.id === shown?.id) {
        // The same book, but with a picture or a text the page does not have.
        if (!whole || pictures(next) === pictures(whole)) return [];
        patched.delete(next.id);
        return [{ building: true, quiet: true }, change];
      }
      if (isBehind(next)) return [];
      // The book on show, read again without a sheet that is drawn differently, as when Lightroom connects: the page keeps
      // its drawing, and any editor in it, and only takes what is known of the sources now.
      const { followed } = next;
      if (change.redraw?.length === 0 && shown && whole && drawn && followed?.revision === revision && followed?.order === order &&
          drawnPictures(next) === drawnPictures(whole)) {
        whole = { ...whole, sources: next.sources };
        shown = { ...shown, sources: next.sources };
        return [];
      }
      return [change];
    },
  };
}
