// The page channel, who may speak on it, the wall around the network, and the end of a page: node channel.mjs
import { createServer } from 'node:http';
import { createSocket } from 'node:dgram';
import { call } from './call.mjs';
const state = () => call('state');
const at = (l, q) => l.toSorted((a, b) => a - b)[Math.floor(l.length * q)].toFixed(2);
const probe = (port, udp) => `
  const seen = {}, wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const attempt = async (name, f) => { try { seen[name] = String(await Promise.race([f(), wait(1500).then(() => 'timeout')])); } catch (e) { seen[name] = 'refused: ' + e.name; } };
  await attempt('fetch', async () => (await fetch('http://127.0.0.1:${port}/fetch', { mode: 'no-cors' })).type);
  await attempt('image', () => new Promise((r) => { const i = new Image(); i.onload = () => r('loaded'); i.onerror = () => r('refused'); i.src = 'http://127.0.0.1:${port}/image'; }));
  await attempt('style', () => new Promise((r) => { const l = document.createElement('link'); l.rel = 'stylesheet'; l.onload = () => r('loaded'); l.onerror = () => r('refused'); l.href = 'http://127.0.0.1:${port}/style'; document.head.append(l); }));
  await attempt('beacon', async () => navigator.sendBeacon('http://127.0.0.1:${port}/beacon', 'x'));
  await attempt('websocket', () => new Promise((r) => { const s = new WebSocket('ws://127.0.0.1:${port}/socket'); s.onopen = () => r('open'); s.onerror = () => r('refused'); }));
const peer = (w) => async () => { if (!w.RTCPeerConnection) return 'no such thing'; const c = new w.RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:${udp}' }] }); c.createDataChannel('x'); await c.setLocalDescription(await c.createOffer()); await wait(900); c.close(); return 'made'; };
  await attempt('webrtc', peer(window));
  await attempt('webrtc in a blank frame', async () => { const f = document.createElement('iframe'); document.body.append(f); const r = await peer(f.contentWindow)(); f.remove(); return r; });
  await attempt('webrtc in a srcdoc frame', async () => { const f = document.createElement('iframe'); f.srcdoc = '<p>x'; document.body.append(f); await wait(200); const r = await peer(f.contentWindow)(); f.remove(); return r; });
  await attempt('popup', async () => String(window.open('http://127.0.0.1:${port}/popup')));
  await attempt('eval', async () => (0, eval)('1+1'));
  return seen;`;
const hits = [];
const server = createServer((q, a) => { hits.push(q.url); a.setHeader('access-control-allow-origin', '*'); a.end('x'); });
server.on('upgrade', (q, s) => { hits.push('ws ' + q.url); s.destroy(); });
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const { port } = server.address();
const stun = createSocket('udp4'); let packets = 0; stun.on('message', () => packets++); await new Promise((r) => stun.bind(0, '127.0.0.1', r));

for (const wall of [true, false]) {
  await call('open', { book: 'spread-starter', wall, withoutPeers: wall }); await call('show', { sheet: 'arriving' });
  for (const frame of [undefined, 'imageflow-render']) { hits.length = packets = 0; const seen = await call('eval', { script: probe(port, stun.address().port), frame }); console.log(`rule list and no WebRTC ${wall}, ${frame ? 'template frame' : 'editor page'}:`, JSON.stringify(seen), 'reached the server:', hits.join() || 'nothing', 'STUN packets', packets); }
  console.log('   navigations refused:', JSON.stringify((await state()).navigations));
}
server.close(); stun.close();

await call('open', { book: 'spread-starter' }); await call('show', { sheet: 'arriving' });
await call('ping', { count: 20 });
for (const [count, length] of [[300, 10], [100, 10_000], [30, 200_000], [10, 2_000_000]]) {
  try { const t = await call('ping', { count, length }); console.log(`ping ${length} characters ×${count}: median ${at(t, .5)} ms, 95% ${at(t, .95)}, worst ${at(t, .9999)}`); } catch (e) { console.log(`ping ${length}: ${e.message.slice(0, 200)}`); }
}
const before = await state();
const spoof = await call('eval', { frame: 'imageflow-render', script: `
  const out = { toApp: typeof window.__imageflowToApp, handler: typeof window.webkit?.messageHandlers?.imageflow };
  try { window.webkit.messageHandlers.imageflow.postMessage('{"kind":"event","name":"selection"}'); out.posted = true; } catch (e) { out.posted = String(e); }
  try { out.parent = String(parent.document); } catch (e) { out.parent = e.name; } try { out.channel = typeof parent.__imageflowChannel; } catch (e) { out.channel = e.name; } return out;` });
await new Promise((r) => setTimeout(r, 200));
const after = await state();
console.log('template frame speaks as the page:', JSON.stringify(spoof), `messages from frames +${after.fromFrames - before.fromFrames}, refused +${after.refused - before.refused}, events +${after.events.length - before.events.length}`);

const sheets = (await call('open', { book: 'spread-starter' })).sheets;
let early = 0; const show = async (sheet) => { for (;;) try { return await call('show', { sheet }); } catch (e) { if (!/does not answer/.test(e.message) || ++early > 200) throw e; await new Promise((r) => setTimeout(r, 5)); } };
const first = await show(sheets[0]), times = [];
for (const sheet of [...sheets.slice(1), ...sheets]) times.push(await call('show', { sheet }));
console.log(`show: asked too early ${early} times; first ${first.toFixed(0)} ms, then median ${at(times, .5)}, worst ${at(times, .9999)}`);
const burst = await Promise.allSettled(sheets.slice(0, 8).map((sheet) => call('show', { sheet })));
const last = await state();
console.log('8 sheets at once:', burst.map((b) => b.status[0]).join(''), 'loads stopped', last.stopped, 'failed', last.requests.filter((r) => r.status !== 200).length);
await call('eval', { script: 'setTimeout(() => location.reload(), 0); return 1' }).catch(() => {});
await new Promise((r) => setTimeout(r, 1500));
const reloaded = await state();
console.log('after reload: connected', reloaded.connected, reloaded.events.filter((e) => e.startsWith('connected')).join(), 'show', (await call('show', { sheet: sheets[2] }).catch((e) => e.message.slice(0, 120))));
