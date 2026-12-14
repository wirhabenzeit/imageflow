import { closeApp, testBook } from './ui-actions.mjs';
import assert from 'node:assert/strict';
import dgram from 'node:dgram';
import { mkdtemp, rm } from 'node:fs/promises';
import net from 'node:net';
import { networkInterfaces } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';

// A template reaches no host the user did not allow, also not through WebRTC, which no content security policy stops
// (desktop/network-gate.ts). A render frame asks a STUN and three TURN servers here, over UDP, TCP and TLS, from its
// own window and from child frames: nothing may arrive. The listeners are on this Mac's network address, because
// Chromium never sends loopback connections through a proxy; without a network the check is skipped.
const root = fileURLToPath(new URL('../', import.meta.url));
const lan = Object.values(networkInterfaces()).flat().find((address) => address.family === 'IPv4' && !address.internal)?.address;
if (!lan) { console.log('Network gate smoke test skipped: this Mac has no network address.'); process.exit(0); }
const work = await mkdtemp(join(root, '.build', 'network-gate-'));
const arrived = { udp: 0, tcp: 0 };
const udp = dgram.createSocket('udp4').on('message', () => { arrived.udp++; });
await new Promise((resolve) => udp.bind(0, '0.0.0.0', resolve));
const tcp = net.createServer((socket) => { arrived.tcp++; socket.on('error', () => {}); socket.destroy(); });
await new Promise((resolve) => tcp.listen(0, '0.0.0.0', resolve));

let app;
try {
  app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
    env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' }, timeout: 15000 });
  const w = await testBook(app, join(work, 'Book.imageflow'), true);
  await w.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();

  // The listeners work: a connection from outside the app arrives.
  await new Promise((resolve, reject) => net.connect(tcp.address().port, lan).on('connect', function () { this.destroy(); resolve(); }).on('error', reject));
  await new Promise((resolve) => setTimeout(resolve, 200));
  assert.equal(arrived.tcp, 1, 'the TCP listener is reachable on ' + lan);
  arrived.tcp = 0;

  const frame = w.frames().find((frame) => frame.url().includes('view=sheet'));
  const attempts = await frame.evaluate(async ([lan, udpPort, tcpPort]) => {
    const connect = async (constructor) => {
      if (!constructor) return 'none';
      const peer = new constructor({ iceServers: [
        { urls: 'stun:' + lan + ':' + udpPort },
        { urls: 'turn:' + lan + ':' + udpPort, username: 'u', credential: 'c' },
        { urls: 'turn:' + lan + ':' + tcpPort + '?transport=tcp', username: 'u', credential: 'c' },
        { urls: 'turns:' + lan + ':' + tcpPort + '?transport=tcp', username: 'u', credential: 'c' },
      ] });
      peer.createDataChannel('x');
      await peer.setLocalDescription(await peer.createOffer());
      return 'asked';
    };
    const blank = document.createElement('iframe');
    const written = document.createElement('iframe');
    written.srcdoc = '<p>x</p>';
    document.body.append(blank, written);
    const asked = [await connect(window.RTCPeerConnection), await connect(blank.contentWindow.RTCPeerConnection), await connect(written.contentWindow.RTCPeerConnection)];
    await new Promise((resolve) => setTimeout(resolve, 4000));
    blank.remove(); written.remove();
    return asked;
  }, [lan, udp.address().port, tcp.address().port]);
  assert.ok(attempts.includes('asked'), 'the frame tried a peer connection');
  assert.deepEqual(arrived, { udp: 0, tcp: 0 }, 'nothing a peer connection sends leaves the app');

  // The windows' session knows only the hosts the open books allow: the starter's map tiles, and no other.
  const routes = await app.evaluate(async ({ session }) => ({
    unlisted: await session.defaultSession.resolveProxy('https://example.com/'),
    address: await session.defaultSession.resolveProxy('https://203.0.113.7:3478/'),
    tiles: await session.defaultSession.resolveProxy('https://tiles.openfreemap.org/planet'),
    system: await session.fromPartition('imageflow-system-network').resolveProxy('https://tiles.openfreemap.org/planet'),
  }));
  assert.equal(routes.unlisted, 'PROXY 127.0.0.1:9');
  assert.equal(routes.address, 'PROXY 127.0.0.1:9');
  assert.equal(routes.tiles, routes.system, 'an allowed origin keeps the route of the system proxy settings');
  console.log('Network gate smoke test passed.');
} finally {
  if (app) await closeApp(app);
  udp.close(); tcp.close();
  await rm(work, { recursive: true, force: true });
}
