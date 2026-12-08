import { framePolicy, renderIdOrigins, viewerPolicy } from './policy';

/*
 * The Cloudflare Worker in front of the viewer's static files (wrangler.jsonc). One deployment answers two hosts:
 *
 * - the viewer's origin, which holds the iCloud session: the page (index.html) and its scripts;
 * - the render origin, where a book's template code runs (ADR 0006): the bridge, the service worker, and the render
 *   frames at /render/<id>, each with its Content Security Policy.
 *
 * It keeps no state and sees no book: the browser reads iCloud itself. Its one decision is a frame's policy, which
 * has to come from somewhere template code cannot write (policy.ts).
 */

type Env = { ASSETS: { fetch(request: Request): Promise<Response> }; VIEWER_ORIGIN: string; RENDER_ORIGIN: string };

// Each origin serves only its own pages; the scripts and styles under /assets/ are shared.
const viewerPages = new Set(['/', '/index.html']);
const viewerStatic = new Set(['/manifest.webmanifest', '/apple-touch-icon.png', '/icon-192.png', '/icon-512.png']);
const renderPages = new Set(['/bridge.html', '/sw.js']);
const framePath = /^\/render\/([\w-]+)$/;

const common = { 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer' };
const withHeaders = (response: Response, headers: Record<string, string>) => {
  const copy = new Response(response.body, response);
  for (const [name, value] of Object.entries({ ...common, ...headers })) copy.headers.set(name, value);
  return copy;
};
const notFound = () => new Response('Not found', { status: 404, headers: common });

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    if (request.method !== 'GET' && request.method !== 'HEAD') return new Response('Method not allowed', { status: 405, headers: common });
    const asset = (path: string) => env.ASSETS.fetch(new Request(new URL(path, url), { method: request.method, headers: request.headers }));
    const shared = url.pathname.startsWith('/assets/');

    if (url.origin === env.VIEWER_ORIGIN) {
      if (viewerStatic.has(url.pathname)) {
        return withHeaders(await asset(url.pathname), url.pathname === '/manifest.webmanifest'
          ? { 'Content-Type': 'application/manifest+json', 'Cache-Control': 'no-cache' } : {});
      }
      if (!shared && !viewerPages.has(url.pathname)) return notFound();
      return withHeaders(await asset(shared ? url.pathname : '/index.html'), shared ? {} : { 'Content-Security-Policy': viewerPolicy(env.RENDER_ORIGIN), 'Cache-Control': 'no-cache' });
    }

    if (url.origin === env.RENDER_ORIGIN) {
      const frame = framePath.exec(url.pathname);
      if (frame) {
        const named = renderIdOrigins(frame[1]);
        if (!named) return notFound();
        // The browser says who started this navigation, and scripts cannot set these headers. Only a frame opened by
        // another origin, which `frame-ancestors` narrows to the viewer, gets the network origins its address names. A
        // frame that template code navigates (same-origin) or a browser that does not say gets none.
        const site = request.headers.get('Sec-Fetch-Site');
        const opened = request.headers.get('Sec-Fetch-Dest') === 'iframe' && (site === 'same-site' || site === 'cross-site');
        return withHeaders(await asset('/frame.html'), {
          'Content-Security-Policy': framePolicy(opened ? named : [], env.VIEWER_ORIGIN), 'Cache-Control': 'no-store',
          // The viewer frames this page from another origin.
          'Cross-Origin-Resource-Policy': 'cross-origin',
        });
      }
      if (!shared && !renderPages.has(url.pathname)) return notFound();
      // The bridge is a page too: it runs no template code, and nothing but the viewer may frame it.
      // `img-src blob:` lets it decode cached preview blobs onto a canvas to turn/mirror photos outside the service worker.
      return withHeaders(await asset(url.pathname), shared ? {} : {
        'Cache-Control': 'no-cache',
        ...(url.pathname === '/bridge.html' ? { 'Content-Security-Policy': "default-src 'none'; script-src 'self'; connect-src 'self'; img-src blob:; frame-ancestors " + env.VIEWER_ORIGIN + "; base-uri 'none'" } : {}),
      });
    }

    return notFound();
  },
};
