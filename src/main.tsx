import { createRoot } from 'react-dom/client';
import './styles.css';
import type { PresentationHost } from './desktop';

// The two pages of the native app that the build of this folder makes (`editor` in mac/bundle.sh): the frames that draw the sheets, and the presentation. The page of the canvas is mac/web.
const root = document.getElementById('root')!;
// Render frames: the book's own host, and the thumbnails' (src/desktop.ts).
if ((window.location.hostname === 'render' || window.location.hostname === 'thumbs') && window.location.pathname.startsWith('/render/')) {
  void import('./render').then(({ startRender }) => startRender(root));
} else if (window.location.pathname === '/presentation') {
  document.title = 'Presentation';
  // Set by the page's first script (mac/web/presentation-bridge.ts). Only this page has it, so no other module can name it.
  const { imageflow } = window as Window & { imageflow?: PresentationHost };
  void import('./PresentationWindow').then(({ PresentationWindow }) => createRoot(root).render(<PresentationWindow api={imageflow} />));
}
