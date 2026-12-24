// The photos of a book whose app reads them (docs/decisions/0018), in a library (Apple Photos, Lightroom Classic) or in a file: the app connects to the
// libraries, finds and watches the files, stores the previews in the shared store and hands over how each photo is (`openBook`, `showPictures`). Nothing
// here observes a library, opens a photo or fetches a preview for the editor.
//
// `provider` stands in for a library's provider wherever the desktop modules ask one: a load of the book, a Book check, an export. It answers with what
// was handed over. Only the pixels an export prints come from the file, or from the library itself by way of the app: `lightroomJob`, and the Photos requests of
// photos-remote.ts.
import { assetFactSchema } from '../../src/asset-facts';
import type { AssetFact } from '../../src/asset-facts';
import type { Locator } from '../../src/source-locator';
import type { AssetFacts } from '../../desktop/asset-facts';
import { LightroomOffline } from '../../desktop/lightroom/bridge';
import type { LightroomConnection } from '../../desktop/lightroom/bridge';
import type { LightroomPort } from '../../desktop/providers/lightroom';
import type { OpenProject } from '../../desktop/project';
import type { Observed, SourceProvider } from '../../desktop/source-provider';
import type { ServiceParams } from '../../src/service-protocol';
import type { AskApp } from './photos-remote';

// A file's fact has no revision of its own: its digest is of its bytes, and tells its contents.
type Fact = AssetFact & Required<Pick<AssetFact, 'revisions'>>;
const withRevision = (fact: AssetFact | undefined): Fact | undefined => fact && { ...fact, revisions: fact.revisions ?? { revision: fact.digest } };

export type PictureReport = ServiceParams<'showPictures'>['reports'][string];
type LightroomPluginState = ServiceParams<'lightroomChanged'>['lightroom'];
type Handed = { report: PictureReport; fact?: Fact };

/** The plugin that is connected to the app. */
export type AppLightroom = LightroomPort & { connected(plugin: LightroomPluginState): void };

export function appLightroom(ask: AskApp, plugin: LightroomPluginState): AppLightroom {
  const connectionOf = ({ catalog, version }: LightroomPluginState): LightroomConnection | undefined => catalog && version !== undefined ? { catalog, plugin: { version } } : undefined;
  let connection = connectionOf(plugin);
  return {
    get connection() { return connection; },
    connected(next) { connection = connectionOf(next); },
    async request<T>(job: string, payload: Record<string, unknown>, { timeout = 60_000, signal }: { timeout?: number; signal?: AbortSignal } = {}) {
      if (!connection) throw new LightroomOffline();
      try {
        const { result } = await ask('lightroomJob', { job, payload: JSON.stringify(payload), timeoutMs: timeout }, { signal });
        return JSON.parse(result) as T;
      } catch (error) {
        if ((error as { code?: unknown })?.code === 'LIGHTROOM_OFFLINE') throw new LightroomOffline((error as Error).message);
        throw error;
      }
    },
    // The app watches the photos.
    track: () => () => {},
    onChanges: () => () => {},
    onConnection: () => () => {},
  };
}

export class HandedPictures {
  private readonly handed = new Map<string, Handed>();
  /** Photos whose original an export just got at another revision than the one handed over. */
  private readonly moved = new Set<string>();

  constructor(reports: Record<string, PictureReport>, readonly lightroom: AppLightroom) { this.take(reports); }

  /** Takes what the app hands over, and returns the IDs. */
  take(reports: Record<string, PictureReport>): string[] {
    for (const [id, report] of Object.entries(reports)) {
      const fact = report.fact === undefined ? undefined : withRevision(assetFactSchema.safeParse(JSON.parse(report.fact)).data);
      this.handed.set(id, { report, ...(fact ? { fact } : {}) });
      this.moved.delete(id);
    }
    return Object.keys(reports);
  }

  /** What stands for the content of a photo, for comparisons: another one means that it looks or is otherwise. */
  content(id: string) {
    const { report, fact } = this.handed.get(id) ?? {};
    return report && [report.state, fact?.digest, fact?.revisions.revision].join(':');
  }

  /** Has the open book know these facts, by which the photos are laid out and drawn. */
  recordIn(facts: AssetFacts, ids: Iterable<string> = this.handed.keys()) {
    for (const id of ids) {
      const { report, fact } = this.handed.get(id)!;
      // That of a photo without a preview describes nothing that is stored.
      if (fact && report.state !== 'pending') facts.provide(id, fact);
    }
  }

  /** `files`: the provider that reads the files, which an export still does. */
  fileProvider<L extends Locator>(files: SourceProvider<L>): SourceProvider<L> {
    const { handed } = this;
    const handedOver = this.provider(files);
    return {
      provider: files.provider,
      async observe(book, refs, options) {
        if (options?.originals) return files.observe(book, refs, options);
        return (await handedOver.observe(book, refs, options)).map((answer, index) => {
          if (answer.state !== 'available') return { ...answer, lastPreview: true };
          const modified = handed.get(refs[index].id)?.report.modified;
          return modified ? { ...answer, modified } : answer;
        });
      },
      materialize: (...args) => files.materialize(...args),
      watch: () => () => {},
      repairs: (state) => files.repairs(state),
    };
  }

  /** `library`: the provider that would read the photos here, which is asked for originals only. */
  provider<L extends Locator>(library: SourceProvider<L>): SourceProvider<L> {
    const { handed, moved } = this;
    const observed = (id: string): Observed => {
      const { report, fact } = handed.get(id) ?? {};
      if (!report) return { state: 'unreadable', problem: 'The app has not said yet how this photo is.' };
      if (report.state !== 'available' && report.state !== 'pending') return { state: report.state, problem: report.problem ?? 'Original unavailable.' };
      if (!fact) return { state: 'unreadable', problem: 'Original unavailable: ' + (report.problem ?? 'The app told nothing of this photo.') };
      const { width, height, captured, location, camera, provided, extra, revisions } = fact;
      return { state: 'available', facts: { width, height, captured, location, camera, provided, extra },
        // A preview from before the latest edit: the photo has a content that no preview is stored of.
        revisions: report.outOfDate ? { revision: revisions.revision, contentRevision: 'newer than ' + fact.digest } : revisions };
    };
    return {
      provider: library.provider,
      async observe(book, refs, options) {
        const answers = refs.map(({ id }) => observed(id));
        // Asked again by the export that found it changed: the app may not have heard of that yet.
        const again = refs.flatMap((ref, index) => moved.has(ref.id) ? [{ ref, index }] : []);
        if (again.length) for (const [at, answer] of (await library.observe(book, again.map(({ ref }) => ref), options)).entries()) answers[again[at].index] = answer;
        return answers;
      },
      // Asked for by an export alone, of a photo that has no picture at all yet; the previews of the editor are the app's.
      ...(library.preview ? { preview: (...args) => library.preview!(...args) } : {}),
      async *materialize(book, refs, options) {
        for await (const result of library.materialize(book, refs, options)) {
          if ('file' in result && result.before.revision !== handed.get(result.id)?.fact?.revisions?.revision) moved.add(result.id);
          yield result;
        }
      },
      watch: () => () => {},
      repairs: (state) => library.repairs(state),
    };
  }
}

/** Whether a photo looks or is described otherwise in `next` than in `before`. */
export function showsOtherwise(before: OpenProject, next: OpenProject, id: string) {
  const told = (book: OpenProject) => {
    const { key, width, height, captured, location, camera, provided, extra, problem, estimatedCapture } = book.photos.get(id) ?? {};
    return JSON.stringify([key, width, height, captured, location, camera, provided, extra, problem, estimatedCapture, book.sources?.['photo:' + id], book.unavailablePhotos?.[id]]);
  };
  return told(before) !== told(next);
}
