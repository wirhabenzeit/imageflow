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
 * Builds an editor photo URL for one photo. When a per-document `scope` and 64-hex rendition `key` are present,
 * the URL stays stable across ordinary edits and changes when the photo's rendition key changes or the book reloads.
 * `kind` is the photo route used by the render frame (`photo` for previews, `thumb` for thumbnails).
 */
export function editorPhotoUrl(sessionId: string, photoId: string, key: string, options?: EditorPhotoRouteOptions, kind: 'photo' | 'thumb' = 'photo') {
  if (options?.scope && scopeUuid.test(options.scope) && hashKey.test(key)) {
    return renderOrigin + '/render/photos/' + options.scope + '/' + (options.epoch ?? 0) + '-' + key + '/' + kind + '/' + photoId;
  }
  return renderOrigin + '/render/' + sessionId + '/' + kind + '/' + photoId;
}

/** The editor thumbnail URL for one photo. */
export function editorThumbUrl(sessionId: string, photoId: string, key: string, options?: EditorPhotoRouteOptions) {
  return editorPhotoUrl(sessionId, photoId, key, options, 'thumb');
}

export type ParsedKeyedPhoto = {
  scope: string;
  epoch: number;
  key: string;
  kind: 'photo' | 'thumb' | 'proof-photo';
  photoId: string;
  width?: number;
  orientation: Orientation;
};

// Matches URLs emitted by `editorPhotoUrl`, `editorThumbUrl`, `photoPreviewUrl`, `orientedSource` and export sizing.
const keyedPhotoPath = /^\/render\/photos\/([a-f0-9-]{36})\/(\d+)-([a-f0-9]{64})\/(?:turned\/(\d+m?)\/)?(photo|thumb|proof-photo)\/([\w-]+)(?:\/([1-9]\d{0,5}))?$/;

export function parseKeyedPhotoPath(pathname: string): ParsedKeyedPhoto | undefined {
  const match = keyedPhotoPath.exec(pathname);
  if (!match) return undefined;
  const [, scope, epoch, key, turned, kind, photoId, width] = match;
  const orientation = turned === undefined ? upright : parseOrientation(turned);
  if (!orientation) return undefined;
  return { scope, epoch: Number(epoch), key, kind: kind as ParsedKeyedPhoto['kind'], photoId, ...(width ? { width: Number(width) } : {}), orientation };
}

export function keyedPhotoRendition(kind: ParsedKeyedPhoto['kind']): 'thumb' | 'preview' | 'export' {
  return kind === 'thumb' ? 'thumb' : kind === 'proof-photo' ? 'export' : 'preview';
}

export async function resolveKeyedPhoto(
  pathname: string,
  scopes: PhotoScopes,
  serveFile: (photo: ProjectPhoto, rendition: 'thumb' | 'preview', priority: 0 | 1, orientation: Orientation, width?: number) => Promise<Response>,
): Promise<Response | undefined> {
  if (!pathname.startsWith('/render/photos/')) return undefined;
  const parsed = parseKeyedPhotoPath(pathname);
  if (!parsed) return new Response(null, { status: 404 });
  const photo = scopes.get(parsed.scope)?.(parsed.photoId, parsed.key);
  if (!photo) return new Response(null, { status: 404 });
  const rendition = keyedPhotoRendition(parsed.kind);
  const serve = serveFile as unknown as (photo: ProjectPhoto, rendition: 'thumb' | 'preview' | 'export', priority: 0 | 1,
    orientation: Orientation, width?: number) => Promise<Response>;
  return serve(photo, rendition, rendition === 'preview' ? 0 : 1, parsed.orientation, parsed.width);
}
