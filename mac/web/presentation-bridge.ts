// The first script of the page that presents a book in the native app (mac/Sources/App/BookPresentation.swift): it brings the message channel to the app,
// and defines the part of `window.imageflow` that src/PresentationWindow.tsx and src/Presentation.tsx use: the book, read from the app
// at addresses of the page's own, and news of it. Nothing here changes the book.
import type { DesktopApi, ProjectSummary } from '../../src/desktop';
import type { PageAsks } from '../../src/page-protocol';
import { connectPage } from './page-base';

type ZoomCommand = PageAsks['presentationZoom']['params']['command'];

const channel = connectPage();
const start = new URLSearchParams(location.search).get('spread') ?? '';
const listeners = { project: new Set<Parameters<DesktopApi['onProjectChanged']>[0]>(), command: new Set<(command: ZoomCommand) => void>() };
const on = <T>(set: Set<T>) => (listener: T) => { set.add(listener); return () => { set.delete(listener); }; };

// One read after the other, each of the newest book.
let shown: string | undefined, reading: Promise<unknown> = Promise.resolve();
const read = () => {
  const next = reading.then(async () => {
    const response = await fetch('/__imageflow/project', { cache: 'no-store' });
    const summary = await response.json().catch(() => undefined) as (ProjectSummary & { error?: string }) | undefined;
    if (!response.ok || !summary || summary.error) throw new Error(summary?.error ?? 'ImageFlow did not answer (' + response.status + ').');
    const isNew = summary.id !== shown;
    shown = summary.id;
    return { summary: summary as ProjectSummary, isNew };
  });
  reading = next.catch(() => undefined);
  return next;
};

const api: Pick<DesktopApi, 'presentationState' | 'onProjectChanged' | 'onCommand' | 'setPresentationSpread' | 'closePresentation'> = {
  presentationState: () => read().then(({ summary }) => ({ value: { summary, start } }), (error: Error) => ({ error: error.message })),
  onProjectChanged: on(listeners.project),
  onCommand: on(listeners.command),
  setPresentationSpread: async (spread) => channel.event('presentation', { spread, ended: false }),
  closePresentation: async (spread) => channel.event('presentation', { ...(spread ? { spread } : {}), ended: true }),
};
Object.assign(window, { imageflow: api });

channel.onEvent('bookChanged', ({ id }) => {
  if (id === shown) return;
  read().then(({ summary, isNew }) => { if (isNew) for (const listener of listeners.project) listener({ value: summary }); })
    .catch((error) => console.error('ImageFlow could not read the changed book:', error));
});
channel.answer('presentationZoom', ({ command }) => {
  for (const listener of listeners.command) listener(command);
  return { ok: listeners.command.size > 0 };
});
channel.announce();
