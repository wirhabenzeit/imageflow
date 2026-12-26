// Runs in the page that presents a book in the native app (mac/Sources/App/BookPresentation.swift), behind the message channel (page-host.ts) and before
// the app of the page. Defines the part of `window.imageflow` that src/PresentationWindow.tsx and src/Presentation.tsx use: the book, read from the app
// at addresses of the page's own, and news of it. Nothing here changes the book.
(function () {
  const channel = window.__imageflowChannel;
  const start = new URLSearchParams(location.search).get('spread') ?? '';
  const listeners = { project: new Set(), command: new Set() };
  const on = (set) => (listener) => { set.add(listener); return () => { set.delete(listener); }; };

  // One read after the other, each of the newest book.
  let shown, reading = Promise.resolve();
  const read = () => {
    const next = reading.then(async () => {
      const response = await fetch('/__imageflow/project', { cache: 'no-store' });
      const summary = await response.json().catch(() => undefined);
      if (!response.ok || !summary || summary.error) throw new Error(summary?.error ?? 'ImageFlow did not answer (' + response.status + ').');
      const isNew = summary.id !== shown;
      shown = summary.id;
      return { summary, isNew };
    });
    reading = next.catch(() => undefined);
    return next;
  };

  window.imageflow = {
    presentationState: () => read().then(({ summary }) => ({ value: { summary, start } }), (error) => ({ error: error.message })),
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
})();
