// The page that presents a book in the native app (mac/Sources/App/BookPresentation.swift): src/Presentation.tsx, with the book read from the app at addresses of the page's own, news of it, and what
// the presentation tells the app (`PresentationHost` of src/page-hosts.ts). Nothing here changes the book.
import { createRoot } from 'react-dom/client';
import '../../src/styles.css';
import type { ProjectSummary } from '../../src/book-summary';
import type { PresentationHost } from '../../src/page-hosts';
import { setAppOrigins } from './app-origins';
import { connectPage } from './page-base';
import { PresentationWindow } from './PresentationWindow';

setAppOrigins(window.location);
const channel = connectPage();
const start = new URLSearchParams(location.search).get('spread') ?? '';
const listeners = { project: new Set<Parameters<PresentationHost['onProjectChanged']>[0]>(), command: new Set<Parameters<PresentationHost['onCommand']>[0]>() };
const on = <T,>(set: Set<T>) => (listener: T) => { set.add(listener); return () => { set.delete(listener); }; };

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

const api: PresentationHost = {
  presentationState: () => read().then(({ summary }) => ({ value: { summary, start } }), (error: Error) => ({ error: error.message })),
  onProjectChanged: on(listeners.project),
  onCommand: on(listeners.command),
  setPresentationSpread: async (spread) => channel.event('presentation', { spread, ended: false }),
  closePresentation: async (spread) => channel.event('presentation', { ...(spread ? { spread } : {}), ended: true }),
};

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
createRoot(document.getElementById('root')!).render(<PresentationWindow api={api} />);
