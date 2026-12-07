// The viewer's origin, which holds the CloudKit session, and the render origin, where template code runs (ADR 0006).
// The same dev server answers both: http://localhost:5173 and http://[::1]:5173.
export const viewerAt = (import.meta.env.VITE_VIEWER_ORIGIN as string | undefined) ?? 'http://localhost:5173';
export const renderAt = (import.meta.env.VITE_RENDER_ORIGIN as string | undefined) ?? 'http://[::1]:5173';
