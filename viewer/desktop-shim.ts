// src/desktop.ts for the browser (vite.config.ts swaps it in for every import of './desktop' from src/): the same module,
// with the app's imageflow:// origins replaced by the viewer's and the render origin's. As in the app (ADR 0006), the
// render frames, which run template code, are on an origin of their own, apart from the page that holds the CloudKit
// session. The thumbnails share the render origin here.
export * from '../src/desktop';
import { renderAt, viewerAt } from './origins';

export const editorURL = viewerAt + '/';
export const renderOrigin = renderAt;
// What a message to a render frame is addressed to: with the app's, no frame of this page would get any, and a book would never be shown.
export const renderTarget = renderAt;
export const thumbsOrigin = renderAt;
export const renderOrigins: readonly string[] = [renderAt];
export const isRenderOrigin = (origin: string) => origin === renderAt;
