// Stands in for a listener the page does not have: WebKit's gesturechange, told as the ctrl-wheel a trackpad pinch is on the Mac;
// and CropEditor.tsx takes the moves of either finger for a drag, which has to stop while there are two.
import { call } from './call.mjs';
await call('eval', { script: `let last = 1; const on = (e) => { e.preventDefault(); if (e.type === 'gesturestart') { last = 1; return; }
  document.elementFromPoint(e.clientX, e.clientY)?.dispatchEvent(new WheelEvent('wheel', { bubbles: true, cancelable: true, ctrlKey: true, clientX: e.clientX, clientY: e.clientY, deltaY: -100 * Math.log(e.scale / last) })); last = e.scale; };
  const down = new Set(); window.addEventListener('pointerdown', (e) => down.add(e.pointerId), true); for (const t of ['pointerup', 'pointercancel']) window.addEventListener(t, (e) => setTimeout(() => down.delete(e.pointerId)), true);
  window.addEventListener('pointermove', (e) => { if (down.size > 1) e.stopImmediatePropagation(); }, true);
  for (const t of ['gesturestart', 'gesturechange', 'gestureend']) window.addEventListener(t, on, { passive: false }); return 1;` });
