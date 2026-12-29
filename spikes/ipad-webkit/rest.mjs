// Uploads through the scheme handler, the page without a viewport, memory, and a web process that is killed: node rest.mjs
import { execFileSync } from 'node:child_process';
import { call } from './call.mjs';
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const device = process.argv[2];
// Only this simulator's processes: children of its own launchd.
const processes = () => {
  const rows = execFileSync('ps', ['-axo', 'pid=,ppid=,rss=,command='], { encoding: 'utf8', maxBuffer: 1 << 26 }).split('\n').map((l) => l.trim().match(/^(\d+)\s+(\d+)\s+(\d+)\s+(.*)$/)).filter(Boolean).map(([, pid, parent, rss, command]) => ({ pid: +pid, parent: +parent, mb: Math.round(rss / 1024), command }));
  const root = rows.find((r) => /^launchd_sim /.test(r.command) && r.command.includes(device));
  return rows.filter((r) => r.parent === root?.pid && /WebKit\.WebContent|Spike\.app\/spike/.test(r.command)).map(({ pid, mb, command }) => ({ pid, mb, what: /WebContent/.test(command) ? 'web' : 'app' }));
};
const start = async (more) => { await call('open', { book: 'starter', ...more }); await call('aspect', { value: 1.98 }); await wait(500); return call('show', { sheet: 'arriving' }); };
await start({ viewport: false });
console.log('without a viewport the page is', await call('eval', { script: 'return [innerWidth, innerHeight, visualViewport.scale, document.querySelector("iframe").getBoundingClientRect().width]' }));
await start();
console.log('with it', await call('eval', { script: 'return [innerWidth, innerHeight, visualViewport.scale, document.querySelector("iframe").getBoundingClientRect().width]' }));
const before = (await call('state')).requests.length;
console.log('PUT', JSON.stringify(await call('eval', { frame: 'spread=arriving', script: `const out = {}, bytes = new Uint8Array(3_000_000).fill(7);
  for (const [name, body] of [['text', 'x'.repeat(1000)], ['bytes', bytes], ['blob', new Blob([bytes], { type: 'image/png' })]]) { try { out[name] = (await fetch('/__spike/' + name, { method: 'PUT', body })).status; } catch (e) { out[name] = String(e); } } return out;` })), 'arrived:', (await call('state')).requests.slice(before).filter((r) => r.method === 'PUT').map((r) => r.url.split('/').pop() + ' ' + r.uploaded).join(', '));
const sheets = (await call('open', { book: 'starter' })).sheets; await wait(500);
const show = async (sheet) => { for (let i = 0; ; i++) try { return await call('show', { sheet }); } catch (e) { if (i > 100 || !/does not answer/.test(e.message)) throw e; if (!i) console.log('asked before the page had said what it answers'); await wait(5); } };
for (const sheet of sheets) await show(sheet);
const all = processes(); console.log('after 18 sheets', JSON.stringify(all));
const web = all.filter((p) => p.what === 'web');
for (const { pid } of web) process.kill(pid, 'SIGKILL');
await wait(1500);
const state = await call('state');
console.log('web process killed: ended', state.ended, 'connected', state.connected, 'a later show:', await call('show', { sheet: 'arriving' }).catch((e) => e.message.slice(0, 160)));
