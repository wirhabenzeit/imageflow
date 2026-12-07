// The viewer's origin, which holds the iCloud session, and the render origin, where template code runs (ADR 0006).
// A production build takes them from .env.production; any other build is for `wrangler dev --env local`, where one
// local server answers both names. They must match the Worker's VIEWER_ORIGIN and RENDER_ORIGIN (wrangler.jsonc).
export const viewerAt = (import.meta.env.VITE_VIEWER_ORIGIN as string | undefined) ?? 'http://localhost:5173';
export const renderAt = (import.meta.env.VITE_RENDER_ORIGIN as string | undefined) ?? 'http://127.0.0.1:5173';
