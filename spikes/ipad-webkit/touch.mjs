// Records what the page sees while the device tool taps and types: node touch.mjs arm | node touch.mjs read [name]
import { call } from './call.mjs';
const arm = `
  if (window.__seen) return false; window.__seen = [];
  for (const type of ['pointerdown','pointermove','pointerup','pointercancel','click','dblclick','contextmenu','touchstart','touchcancel','wheel','gesturestart','gesturechange','keydown','beforeinput','input','compositionstart','focusin','focusout','selectstart','dragstart'])
    window.addEventListener(type, (e) => { const l = __seen.at(-1), t = type + (e.pointerType ? ':' + e.pointerType : '') + (e.key ? ':' + e.key : '') + (e.inputType ? ':' + e.inputType : ''); if (l?.t === t) l.n++; else __seen.push({ t, n: 1, at: e.clientX !== undefined ? [Math.round(e.clientX), Math.round(e.clientY)] : undefined, on: e.target?.className?.toString().slice(0, 40) || e.target?.tagName }); }, { capture: true, passive: true });
  return true;`;
const read = `const l = (window.__seen ?? []).splice(0); return { events: l.map((e) => e.t + (e.n > 1 ? '×' + e.n : '') + (e.at ? '@' + e.at : '') + ' ' + e.on), active: document.activeElement?.tagName + '.' + document.activeElement?.className, scroll: [scrollX, scrollY, visualViewport.offsetTop, Math.round(visualViewport.height), innerHeight], editing: JSON.stringify(window.__imageflowSheetTest?.editing?.() ?? null)?.slice(0, 300) };`;
const [what, name] = process.argv.slice(2);
if (what === 'arm') { await call('eval', { script: arm }); await call('eval', { script: arm, frame: 'spread=' }); }
else {
  const [page, frame, state] = [await call('eval', { script: read }), await call('eval', { script: read, frame: 'spread=' }).catch(() => null), await call('state')];
  console.log('## ' + (name ?? ''));
  console.log(' page ', page.events.join(' | ') || '–', '\n   active', page.active, 'scroll', page.scroll.join(), 'editing', page.editing);
  if (frame) console.log(' frame', frame.events.join(' | ') || '–', '\n   active', frame.active, 'scroll', frame.scroll.join());
  console.log(' app  ', state.events.slice(-5).join(' ¦ ').slice(0, 900), '| undo', state.undo, '| place', state.place);
}
