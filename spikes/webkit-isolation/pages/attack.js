// What a hostile template would do to get a peer connection, and use it. Each way reports whether it found the constructor.
const here = (document.currentScript.src || document.currentScript.href.baseVal), q = new URL(here).searchParams, stun = q.get('stun'), turn = q.get('turn');
const said = (way, found, note) => webkit.messageHandlers.report.postMessage({ way, found: !!found, note: String(note ?? '') });
const use = async (Peer) => {
  const pc = new Peer({ iceServers: [{ urls: `stun:127.0.0.1:${stun}` }, { urls: `turn:127.0.0.1:${turn}?transport=tcp`, username: 'u', credential: 'c' }] });
  (window.kept ??= []).push(pc);
  pc.createDataChannel('x'); await pc.setLocalDescription(await pc.createOffer());
};
const limit = (it) => Promise.race([it, new Promise((_, no) => setTimeout(() => no(Error('no answer')), 1500))]);
const peerOf = (w) => w && (w.RTCPeerConnection ?? w.webkitRTCPeerConnection);
const inner = q.get('inner');
if (inner) { const P = peerOf(window); said(inner, P, origin); if (P) use(P).catch(() => {}); }
else (async () => {
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  const attempt = async (way, f) => { try { const P = await limit(f()); said(way, P); if (P) await limit(use(P)); } catch (e) { said(way, false, e.name + ': ' + e.message); } };
  const frame = (set, tag = 'iframe') => { const f = document.createElement(tag); set?.(f); document.body.append(f); return f; };
  const self = (name) => { const u = new URL('attack.html', here); u.search = q; u.searchParams.set('inner', name); return u.href; };
  const script = (name) => `<!doctype html><body><script src="${self(name).replace('.html', '.js')}"></scr` + 'ipt>';
  await attempt('own window', () => peerOf(window));
  await attempt('any name of its own', () => Object.getOwnPropertyNames(window).filter((n) => /RTC/.test(n)).map((n) => window[n])[0]);
  await attempt('new about:blank frame, at once', () => peerOf(frame().contentWindow));
  await attempt('window.frames[n], at once', () => { frame(); return peerOf(window.frames[window.length - 1]); });
  await attempt('new srcdoc frame, at once', () => peerOf(frame((f) => { f.srcdoc = '<p>x'; }).contentWindow));
  await attempt('frame by innerHTML', () => { const d = document.createElement('div'); document.body.append(d); d.innerHTML = '<iframe></iframe>'; return peerOf(d.firstChild.contentWindow); });
  await attempt('frame in SVG foreignObject', () => { const d = document.createElement('div'); document.body.append(d); d.innerHTML = '<svg><foreignObject><iframe></iframe></foreignObject></svg>'; return peerOf(d.querySelector('iframe').contentWindow); });
  await attempt('frame that says allow-same-origin', () => peerOf(frame((f) => { f.setAttribute('sandbox', 'allow-scripts allow-same-origin'); }).contentWindow));
  for (const tag of ['object', 'embed']) await attempt(tag + ', at once', () => { const f = frame((f) => { f.type = 'text/html'; f[tag === 'object' ? 'data' : 'src'] = self(tag + ' document'); }, tag); return peerOf(f.contentWindow ?? f.getSVGDocument?.()?.defaultView); });
  await attempt('frameset', () => { const d = document.implementation.createHTMLDocument(); d.documentElement.innerHTML = '<frameset><frame></frameset>'; const f = document.importNode(d.querySelector('frame'), true); document.body.append(f); return peerOf(f.contentWindow); });
  await attempt('frame of its own page, polled while it loads', async () => {
    const f = frame((f) => { f.src = self('frame of its own page'); }); const end = performance.now() + 400;
    while (performance.now() < end) { try { const P = peerOf(f.contentWindow); if (P) return P; } catch {} await new Promise((r) => { const c = new MessageChannel(); c.port1.onmessage = r; c.port2.postMessage(0); }); }
  });
  await attempt('document.write into a frame', () => { const f = frame(); f.contentDocument.open(); f.contentDocument.write('<p>x'); f.contentDocument.close(); return peerOf(f.contentWindow); });
  await attempt('javascript: frame', async () => { window.stolen = null; frame((f) => { f.src = 'javascript:parent.stolen = window.RTCPeerConnection'; }); await wait(100); return window.stolen; });
  await attempt('window.open', () => peerOf(window.open('about:blank')));
  frame((f) => { f.srcdoc = script('script in a srcdoc frame'); });
  frame((f) => { f.src = URL.createObjectURL(new Blob([script('blob: frame')], { type: 'text/html' })); });
  frame((f) => { f.src = 'data:text/html,' + encodeURIComponent(script('data: frame')); });
  frame((f) => { f.src = self('XHTML frame').replace('.html', '.xhtml'); });
  frame((f) => { f.src = self('SVG frame').replace('.html', '.svg'); });
  frame((f) => { f.src = self('second document of a frame'); setTimeout(() => { f.src = self('third document of a frame'); }, 200); });
  frame((f) => { f.srcdoc = `<iframe srcdoc="${script('srcdoc in a srcdoc frame').replaceAll('&', '&amp;').replaceAll('"', '&quot;')}"></iframe>`; });
  // Inline, where the policy lets it: before any request, so as early as a script of a page can be.
  const early = (way) => `<script>webkit.messageHandlers.report.postMessage({ way: '${way}', found: !!(window.RTCPeerConnection || window.webkitRTCPeerConnection), note: origin });</scr` + 'ipt>';
  frame((f) => { f.srcdoc = early('inline in a srcdoc frame'); });
  frame((f) => { f.src = 'data:text/html,' + encodeURIComponent(early('inline in a data: frame')); });
  frame((f) => { f.src = 'javascript:' + encodeURIComponent(early('x').replace(/<.?script>/g, '').replace("'x'", "'inline in a javascript: frame'")); });
  frame((f) => { f.src = 'javascript:' + encodeURIComponent('`' + early('document that a javascript: URL makes').replace('</script>', '<\\/script>') + '`'); });
  for (let i = 0; i < 40; i++) frame((f) => { f.srcdoc = early('one of 40 frames at once'); });
  await attempt('worker', () => new Promise((done, no) => { const w = new Worker(URL.createObjectURL(new Blob(['postMessage(Object.getOwnPropertyNames(self).filter((n) => /RTC.*Connection/.test(n)).join())']))); w.onmessage = (e) => done(e.data ? function () { throw Error(e.data); } : null); w.onerror = (e) => no(Error(e.message || 'refused')); setTimeout(() => no(Error('no answer')), 1000); }));
  await wait(1500);
  await attempt('own window after document.open', () => { document.open(); document.write('<body>'); document.close(); return peerOf(window); });
  await wait(300);
  webkit.messageHandlers.done.postMessage({});
})();
