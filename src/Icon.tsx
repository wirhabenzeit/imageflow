const icons = {
  picture: 'M2 2.5h12v11H2zM2 11l4-4 4 4 2-2 2 2M11 5.5a1 1 0 1 1-2 0 1 1 0 1 1 2 0',
  search: 'M11.5 6.5a5 5 0 1 1-10 0 5 5 0 1 1 10 0M10 10l4.5 4.5',
  pencil: 'M3 10.5L10.5 3l2.5 2.5L5.5 13H3zM9 4.5L11.5 7',
  check: 'M3 8l3 3 7-7',
  warning: 'M8 2l6 11H2zM8 6v3M8 11v.1',
  error: 'M8 2.2a5.8 5.8 0 1 0 0 11.6a5.8 5.8 0 1 0 0-11.6M8 5v3.6M8 10.9v.1',
  info: 'M8 2.2a5.8 5.8 0 1 0 0 11.6a5.8 5.8 0 1 0 0-11.6M8 7.4v3.6M8 5v.1',
  document: 'M4 1.5h5l3 3v10H4zM9 1.5v3h3M6 7h4M6 9h4M6 11h3',
  book: 'M4 2.5h8v11H4a1.5 1.5 0 0 1-1.5-1.5V4A1.5 1.5 0 0 1 4 2.5zM5 2.5v11M2.5 11.5H12M7 5h3M7 7h2',
  link: 'M6.5 10.5l3-5M5.8 8.8l-1 1a2.5 2.5 0 0 0 3.5 3.5l2.2-2.2a2.5 2.5 0 0 0 0-3.5M10.2 7.2l1-1a2.5 2.5 0 0 0-3.5-3.5L5.5 4.9a2.5 2.5 0 0 0 0 3.5',
  cog: 'M6.5 2l.4-1h2.2l.4 1 .3 1 1 .6 1.1-.2 1.1-.1 1.1 1.9-.6.9-.7.8v1.2l.7.8.6.9-1.1 1.9-1.1-.1-1.1-.2-1 .6-.3 1-.4 1H6.9l-.4-1-.3-1-1-.6-1.1.2-1.1.1-1.1-1.9.6-.9.7-.8V6.9l-.7-.8-.6-.9L3 3.3l1.1.1 1.1.2 1-.6zM10.25 8a2.25 2.25 0 1 0-4.5 0 2.25 2.25 0 1 0 4.5 0',
  close: 'M4 4l8 8M12 4l-8 8',
  // Three dots: more actions, in a menu.
  more: 'M2.9 8a.6.6 0 1 0 1.2 0a.6.6 0 1 0-1.2 0M7.4 8a.6.6 0 1 0 1.2 0a.6.6 0 1 0-1.2 0M11.9 8a.6.6 0 1 0 1.2 0a.6.6 0 1 0-1.2 0',
  previous: 'M10 3L5 8l5 5',
  next: 'M6 3l5 5-5 5',
  minus: 'M3 8h10',
  plus: 'M8 3v10M3 8h10',
  spreadLayout: 'M2 3h12v10H2z',
  pageLayout: 'M4.5 3h7v10h-7z',
  pageLayouts: 'M1.5 3h5.25v10H1.5zM9.25 3h5.25v10H9.25z',
  workspace: 'M1.5 2.5h13v11h-13zM5 3v10M11 3v10M5 10h6',
  pin: 'M8 2l6 6-2 1-2-1-3 4-3-3 4-3-1-2zM5.5 10.5L2 14',
  sidebarLeft: 'M3 3h10v10H3zM6 3v10',
  sidebarRight: 'M3 3h10v10H3zM10 3v10',
  // The editor panel under the canvas.
  undo: 'M6 4L3 7l3 3M3 7h6a3 3 0 0 1 3 3v2',
  redo: 'M10 4l3 3-3 3M13 7H7a3 3 0 0 0-3 3v2',
  export: 'M8 10V2M5 5l3-3 3 3M3 8v5h10V8',
  import: 'M8 2v8M5 7l3 3 3-3M3 8v5h10V8',
  chevron: 'M5 6l3 3 3-3',
  chevronUp: 'M5 10l3-3 3 3',
  play: 'M5 3l8 5-8 5z',
  add: 'M8 3v10M3 8h10',
  duplicate: 'M5.5 5.5h7v7h-7zM3.5 10.5v-7h7',
  delete: 'M3 4.5h10M6.5 4.5V3h3v1.5M4.5 4.5l.7 8.5h5.6l.7-8.5',
  up: 'M8 13V3M4 7l4-4 4 4',
  down: 'M8 3v10M4 9l4 4 4-4',
  swap: 'M2.5 6h11M10.5 3l3 3-3 3M13.5 10h-11M5.5 7l-3 3 3 3',
  // Settings toolbar: sliders for General, an open book for Templates, a sparkle for agents.
  templates: 'M2.5 3.5H6.5A1.5 1.5 0 0 1 8 5V13A1.5 1.5 0 0 0 6.5 11.5H2.5ZM13.5 3.5H9.5A1.5 1.5 0 0 0 8 5V13A1.5 1.5 0 0 1 9.5 11.5H13.5Z',
  settings: 'M2.5 5h5.5M11.5 5h2M2.5 11h1.5M7.5 11h6M8 5a1.75 1.75 0 1 0 3.5 0a1.75 1.75 0 1 0-3.5 0M4 11a1.75 1.75 0 1 0 3.5 0a1.75 1.75 0 1 0-3.5 0',
  // Settings → Agents: a command line, and a plug for any other app.
  terminal: 'M2 3h12v10H2zM4.5 6l2 2-2 2M8.5 10.5h3',
  plug: 'M5.5 1.5v3M10.5 1.5v3M3.5 4.5h9V7a4.5 4.5 0 0 1-9 0zM8 11.5v3',
  // Sources: a photo in front of another, for the pane of photo sources such as Lightroom Classic.
  sources: 'M4.5 2.5h9v8M2.5 4.5h9v9h-9zM2.5 11.5l2.5-2.5 2 2 1.5-1.5 3 3M8.5 7v.1',
  sync: 'M13 6.5A5 5 0 0 0 3.8 5M3 9.5a5 5 0 0 0 9.2 1.5M3.5 2.5v2.7h2.7M12.5 13.5v-2.7H9.8',
  agent: 'M7 2.5l1.3 3.7 3.7 1.3-3.7 1.3L7 12.5 5.7 8.8 2 7.5l3.7-1.3zM12 10.5l.6 1.4 1.4.6-1.4.6-.6 1.4-.6-1.4-1.4-.6 1.4-.6z',
};
export const Icon = ({ name, size = 14, activeSide }: { name: keyof typeof icons; size?: number; activeSide?: 'left' | 'right' }) => <svg viewBox="0 0 16 16" width={size} height={size} aria-hidden="true">
  {name === 'pageLayouts' ? <>
    <rect data-page-side="left" x="1.5" y="3" width="5.25" height="10" rx=".5" fill="none" stroke={activeSide === 'left' ? 'var(--accent)' : 'var(--muted)'} strokeWidth="1.4" />
    <rect data-page-side="right" x="9.25" y="3" width="5.25" height="10" rx=".5" fill="none" stroke={activeSide === 'right' ? 'var(--accent)' : 'var(--muted)'} strokeWidth="1.4" />
  </> : <path d={icons[name]} fill="none" stroke="currentColor" strokeWidth="1.4" strokeLinecap="round" strokeLinejoin="round" />}
</svg>;

