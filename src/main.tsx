import { createRoot } from 'react-dom/client';
import './styles.css';
import { setAppOrigins } from './app-origins';
import type { PresentationHost } from './page-hosts';

// The two pages of the native app that the build of this folder makes (`editor` in mac/bundle.sh): the frames that draw the sheets, and the presentation. The page of the canvas is mac/web.
setAppOrigins(window.location);
const root = document.getElementById('root')!;
if (window.location.hostname === 'render' && window.location.pathname.startsWith('/render/')) {
  void import('./render').then(({ startRender }) => startRender(root));
} else if (window.location.pathname === '/presentation') {
  document.title = 'Presentation';
  // Set by the page's first script (mac/web/presentation-bridge.ts). Only this page has it, so no other module can name it.
  const { imageflow } = window as Window & { imageflow?: PresentationHost };
  void import('./PresentationWindow').then(({ PresentationWindow }) => createRoot(root).render(<PresentationWindow api={imageflow} />));
}
