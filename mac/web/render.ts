// The page that draws sheets: the frames in the page of a window and in the presentation, the previews, the Book check, the print, and what a template declares (src/render.tsx).
// It is the one page that runs the code of a template. mac/Sources/BookPages serves it at the origin of the render pages, and the viewer has a page like it (viewer/render-frame.ts).
import '../../src/styles.css';
import { startRender } from '../../src/render';
import { setAppOrigins } from './app-origins';

setAppOrigins(window.location);
void startRender(document.getElementById('root')!);
