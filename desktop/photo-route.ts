import { renderOrigin } from '../src/desktop';
import { parseOrientation, upright } from '../src/spread';
import type { Orientation } from '../src/spread';
import type { ProjectPhoto } from './photos';

export type PhotoScopeLookup = (photoId: string, key: string) => ProjectPhoto | undefined;
export type PhotoScopes = Map<string, PhotoScopeLookup>;

export type EditorPhotoRouteOptions = {
  /** Per-document random UUID isolating this open book's editor photos from other open books and template frames. */
  scope?: string;
  /** Incremented on Reload / Retry so a thumbnail that failed once is re-requested even when its file did not change. */
  epoch?: number;
};

const hashKey = /^[a-f0-9]{64}$/;
const scopeUuid = /^[a-f0-9-]{36}$/;

/**
 * Builds the editor thumbnail URL for one photo. When a per-document `scope` and 64-hex rendition `key` are present,
 * the URL stays stable across ordinary edits and changes when the photo's rendition key changes or the book reloads.
 */
export function editorThumbUrl(sessionId: string, photoId: string, key: string, options?: EditorPhotoRouteOptions) {
  if (options?.scope && scopeUuid.test(options.scope) && hashKey.test(key)) {
    return renderOrigin + '/render/photos/' + options.scope + '/' + (options.epoch ?? 0) + '-' + key + '/thumb/' + photoId;
  }
  return renderOrigin + '/render/' + sessionId + '/thumb/' + photoId;
}

export type ParsedKeyedPhoto = {
  scope: string;
  epoch: number;
  key: string;
  kind: 'photo' | 'thumb';
  photoId: string;
  orientation: Orientation;
};

// Matches URLs emitted by `editorThumbUrl`, `photoPreviewUrl`, and `orientedSource`.
const keyedPhotoPath = /^\/render\/photos\/([a-f0-9-]{36})\/(\d+)-([a-f0-9]{64})\/(?:turned\/(\d+m?)\/)?(photo|thumb)\/([\w-]+)$/;

export function parseKeyedPhotoPath(pathname: string): ParsedKeyedPhoto | undefined {
  const match = keyedPhotoPath.exec(pathname);
  if (!match) return undefined;
  const [, scope, epoch, key, turned, kind, photoId] = match;
  const orientation = turned === undefined ? upright : parseOrientation(turned);
  if (!orientation) return undefined;
  return { scope, epoch: Number(epoch), key, kind: kind as 'photo' | 'thumb', photoId, orientation };
}

export async function resolveKeyedPhoto(
  pathname: string,
  scopes: PhotoScopes,
  serveFile: (photo: ProjectPhoto, rendition: 'thumb' | 'preview', priority: 0 | 1, orientation: Orientation) => Promise<Response>,
): Promise<Response | undefined> {
  if (!pathname.startsWith('/render/photos/')) return undefined;
  const parsed = parseKeyedPhotoPath(pathname);
  if (!parsed) return new Response(null, { status: 404 });
  const photo = scopes.get(parsed.scope)?.(parsed.photoId, parsed.key);
  if (!photo) return new Response(null, { status: 404 });
  const rendition = parsed.kind === 'thumb' ? 'thumb' : 'preview';
  return serveFile(photo, rendition, rendition === 'preview' ? 0 : 1, parsed.orientation);
}
