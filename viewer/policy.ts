import { renderPolicy } from './csp';

/*
 * What a render frame may reach (ADR 0006), for the viewer, which decides it, and the Worker, which serves it.
 *
 * Template code runs on the render origin and can write that origin's storage, so the frame's Content Security Policy
 * cannot come from there. The viewer puts the network origins the user allowed into the frame's address instead, as
 * part of the book's render ID, and the Worker (worker.ts) turns them into the policy only for a frame the viewer
 * itself opened. A frame that template code navigates gets the policy without any network origin.
 */

/**
 * Whether a network origin a template declares may go into a Content Security Policy: an https origin and nothing
 * more, so a template cannot add sources or directives (`;`, spaces, paths, wildcards).
 */
export function isNetworkOrigin(value: unknown): value is string {
  if (typeof value !== 'string' || !/^https:\/\/[a-z0-9.-]+(:\d{1,5})?$/.test(value)) return false;
  try { return new URL(value).origin === value; } catch { return false; }
}

// Keep the `book-<uuid>` prefix pattern in sync with `bookOf` in viewer/public/sw.js (which is served unbundled).
const bookUuid = 'book-[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}';
const bookPart = new RegExp('^' + bookUuid + '(?:-[0-9a-fA-F]{1,64})?$');
const bookPrefix = new RegExp('^' + bookUuid);
const revisionPart = /^[0-9a-fA-F]{1,64}$/;
const base64url = (text: string) => btoa(text).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
const fromBase64url = (text: string) => atob(text.replaceAll('-', '+').replaceAll('_', '/'));

/** The `book-<uuid>` prefix of a render ID, independent of revision or allowed network origins. */
export const bookOfRenderId = (id: string) => bookPrefix.exec(id)?.[0] ?? id.split('_')[0];

/**
 * A book's render ID, the `<id>` of `/render/<id>`: the book, an optional hex revision (so updates never collide with
 * cached renders), and after a `_` the network origins its frames may reach. The origins are ASCII (`isNetworkOrigin`),
 * so base64 of the JSON text is enough.
 */
export function renderId(bookId: string, network: readonly string[] = [], revision?: string) {
  const origins = [...new Set(network.filter(isNetworkOrigin))].sort();
  let rev = '';
  if (revision) {
    if (revisionPart.test(revision)) rev = '-' + revision.toLowerCase();
    else console.warn('renderId: ignored non-hex revision', revision);
  }
  return 'book-' + bookId + rev + (origins.length ? '_' + base64url(JSON.stringify(origins)) : '');
}

/** The network origins a render ID names; none when it is not a render ID or names anything but plain https origins. */
export function renderIdOrigins(id: string): string[] | undefined {
  const at = id.indexOf('_');
  if (!bookPart.test(at < 0 ? id : id.slice(0, at))) return undefined;
  if (at < 0) return [];
  try {
    const origins: unknown = JSON.parse(fromBase64url(id.slice(at + 1)));
    return Array.isArray(origins) && origins.every(isNetworkOrigin) ? origins : undefined;
  } catch { return undefined; }
}

// The policy of the app's own render frames (`BookPageServer.policy`, mac/Sources/BookPages/BookPageServer.swift).
const base = "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; img-src 'self' data:";

/**
 * A render frame's policy: the app's (csp.ts), shown only inside the viewer. The frame sets its base to the
 * template's folder. It is sandboxed to scripts and its own origin's storage, so template code cannot open a window or
 * navigate the viewer's page away, which would carry a book's data past `connect-src`.
 */
export const framePolicy = (origins: readonly string[], viewer: string) =>
  renderPolicy(base, origins) + '; frame-ancestors ' + viewer + "; base-uri 'self'; form-action 'none'; sandbox allow-scripts allow-same-origin";

/**
 * The viewer page's policy. It holds the iCloud session, so it runs its own scripts and Apple's CloudKit JS only, and
 * frames nothing but the render origin, so a render frame cannot navigate itself anywhere else with a book's data.
 * esbuild-wasm compiles templates in a worker it starts from a blob.
 */
export const viewerPolicy = (render: string) =>
  "default-src 'none'; script-src 'self' 'wasm-unsafe-eval' https://cdn.apple-cloudkit.com; style-src 'self' 'unsafe-inline'; font-src 'self'; " +
  "img-src 'self' data: blob: https://*.apple.com https://*.apple-cloudkit.com https://*.icloud.com; " +
  "connect-src 'self' https://*.apple-cloudkit.com https://*.icloud.com https://*.icloud-content.com https://*.apple.com; " +
  "manifest-src 'self'; worker-src 'self' blob:; frame-src " + render + " https://*.apple.com https://*.icloud.com; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";
