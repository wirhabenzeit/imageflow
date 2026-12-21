// The Photos library for the document service, answered by the app. The service is a plain Node process without an
// app bundle, so PhotoKit cannot ask the user for access there and reports `unsupported-build`; the app has the bundle,
// the usage description and the system prompt, and reads the library for the service over the protocol
// (`photos*` operations of src/service-protocol.ts). Pictures travel as files, never as bytes in messages.
//
// This is the `PhotosLibrary` of desktop/photos-library.ts for `photosProvider` (desktop/providers/photos.ts):
//   - `status()` is synchronous in that interface, so it answers from the status the app told the service at `hello` and
//     tells it again whenever it changes (`photosStatus`);
//   - the PhotoKit methods (`requestAccess`, `cloudIdentifiers`, `localIdentifiers`, `facts`, `image`, `cancel`,
//     `track`, `onChanges`) are requests to the app, which answers from PhotoKit;
//   - the ImageIO-only methods (`imageInfo`, `decode`, `rendition`, `zoneAt`) need no access to Photos, so they stay on
//     the addon (`base`) where it loads in this process, and are absent where it does not;
//   - `dragged`, `pick` and `cancelPick` are the Electron app's own paths (a drag from Photos.app, the picker as a
//     sheet on an Electron window): the native app picks in Swift and names the photos itself.
import type { AppOperation, AppParams, AppResult } from '../../src/service-protocol';
import type { PhotosAccess, PhotosFacts, PhotosLibrary } from '../../desktop/photos-library';

/** Asks the app; `signal` aborts a request, which tells the app to stop it. */
export type AskApp = <K extends AppOperation>(operation: K, params: AppParams<K>, options?: { signal?: AbortSignal }) => Promise<AppResult<K>>;

/** A PhotoKit-style error: `code` is `<domain>:<code>`, as the addon's errors carry it (desktop/photos-library.ts). */
const failure = (message: string, code: string) => Object.assign(new Error(message), { code });

const noAccess = () => failure('ImageFlow may not read the Photos library.', 'ImageFlowPhotos:3311');

const imageIOMethods = ['imageInfo', 'decode', 'rendition', 'zoneAt'] as const;

/** What `appPhotosLibrary` makes: the library, and the app's side of its changes. */
export type AppPhotosLibrary = PhotosLibrary & {
  /** The app reported its access: `status()` answers it from now on. Returns whether it changed. */
  statusChanged(status: PhotosAccess): boolean;
  /** The app reported photos it was told to track as changed in the library. */
  changed(locals: readonly string[]): void;
  /** The app reported how far an image request has come. */
  progressed(id: number, fraction: number): void;
};

export function appPhotosLibrary({ ask, status: initial, base }: { ask: AskApp; status: PhotosAccess; base?: Partial<PhotosLibrary> }): AppPhotosLibrary {
  let status = initial;
  let listener: ((locals: string[]) => void) | undefined;
  let tracking = 0;
  // Image requests in flight, by the caller's id: what `cancel` stops, and where the app's progress goes.
  const images = new Map<number, { controller: AbortController; progress?: (fraction: number) => void }>();
  let asking: Promise<PhotosAccess> | undefined;

  const library = {
    status: () => status,
    requestAccess() {
      if (status !== 'notDetermined') return Promise.resolve(status);
      // One prompt at a time: whoever asks while it is up hears the same answer.
      return asking ??= ask('photosRequestAccess', {}).then(({ status: answered }) => { status = answered; return answered; })
        .finally(() => { asking = undefined; });
    },
    dragged: () => ({ changeCount: 0, items: [] }),
    // As the addon's own calls, nothing is asked of the library without access: they fail as it fails, which is how the
    // provider tells a photo it may not read (`photosFailure`). `status` is the app's last word, which it sends as it changes.
    async cloudIdentifiers(locals) {
      if (status !== 'authorized') throw noAccess();
      if (!locals.length) return [];
      return (await ask('photosCloudIdentifiers', { locals: [...locals] })).identifiers;
    },
    async localIdentifiers(clouds) {
      if (status !== 'authorized') throw noAccess();
      if (!clouds.length) return [];
      return (await ask('photosLocalIdentifiers', { clouds: [...clouds] })).identifiers;
    },
    async facts(locals) {
      if (status !== 'authorized') throw noAccess();
      if (!locals.length) return [];
      // The protocol's row has `adjusted` absent where PhotoKit says null: the provider reads both the same (`??`).
      return (await ask('photosFacts', { locals: [...locals] })).facts as (PhotosFacts | null)[];
    },
    async image(local, { file, full, id }, progress) {
      if (status !== 'authorized') throw noAccess();
      const controller = new AbortController();
      images.set(id, { controller, ...(progress ? { progress } : {}) });
      try {
        return await ask('photosImage', { local, file, full, id }, { signal: controller.signal });
      } catch (error) {
        // A request cancelled before it was sent, or one the app answered without its code, is the addon's cancelled one.
        if (controller.signal.aborted && typeof (error as { code?: unknown })?.code !== 'string') throw failure('Cancelled.', 'ImageFlowPhotos:3072');
        throw error;
      } finally {
        if (images.get(id)?.controller === controller) images.delete(id);
      }
    },
    cancel(id) { images.get(id)?.controller.abort(); },
    onChanges(next) { listener = next; },
    track(locals) {
      if (status !== 'authorized') return;
      // Numbered, so that the app applies the latest set when requests are handled out of order.
      void ask('photosTrack', { locals: [...locals], generation: ++tracking }).catch(() => {});
    },
    pick: () => Promise.reject(new Error('The native app picks photos itself; the service has no picker.')),
    cancelPick() {},
    statusChanged(next: PhotosAccess) {
      if (next === status) return false;
      status = next;
      return true;
    },
    changed(locals: readonly string[]) { if (locals.length) listener?.([...locals]); },
    progressed(id: number, fraction: number) { images.get(id)?.progress?.(fraction); },
  } as Omit<AppPhotosLibrary, (typeof imageIOMethods)[number]>;
  // The ImageIO methods, bound to the addon, only where it has them.
  const imageIO = Object.fromEntries(imageIOMethods.flatMap((name) => typeof base?.[name] === 'function'
    ? [[name, (base[name] as (...args: unknown[]) => unknown).bind(base)]] : []));
  return Object.assign(library, imageIO) as unknown as AppPhotosLibrary;
}
