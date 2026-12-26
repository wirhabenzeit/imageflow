// Input on the live sheet, which Chromium draws off screen: the pointer, the keyboard, input methods and zoom (surface.mjs), cursors, context menus and
// dropdowns (popups.mjs), and what an input method asks for (text-input.mjs).
// Usage: npm run build && bash mac/build.sh && node mac/checks/input.mjs
import { withApp } from './document-app.mjs';
import { checkPopups } from './popups.mjs';
import { checkSurface } from './surface.mjs';
import { checkTextInput } from './text-input.mjs';

await withApp({}, async ({ request, settled, evaluate, until, quit }) => {
  const { ids } = await settled();
  await request({ cmd: 'sidebar', op: 'select', sheet: ids.indexOf('title') });
  await until('the title page', () => evaluate(`document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread`), (shown) => shown === 'title');
  await settled();
  await checkSurface(request);
  await checkPopups(request);
  await checkTextInput(request);
  await quit();
});
